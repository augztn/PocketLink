#include <jni.h>
#include <android/log.h>
#include <llama.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

namespace {
constexpr const char * kTag = "PocketLinkLocalAI";
std::mutex g_runtime_mutex;
std::atomic<bool> g_cancel_requested{false};
llama_model * g_model = nullptr;
llama_context * g_context = nullptr;
std::once_flag g_backend_once;

void throw_java(JNIEnv * env, const char * message) {
    jclass type = env->FindClass("java/lang/IllegalStateException");
    if (type != nullptr) {
        env->ThrowNew(type, message);
    }
}

void release_runtime_locked() {
    if (g_context != nullptr) {
        llama_free(g_context);
        g_context = nullptr;
    }
    if (g_model != nullptr) {
        llama_model_free(g_model);
        g_model = nullptr;
    }
}

void append_utf8(std::string & output, uint32_t codepoint) {
    if (codepoint <= 0x7F) {
        output.push_back(static_cast<char>(codepoint));
    } else if (codepoint <= 0x7FF) {
        output.push_back(static_cast<char>(0xC0 | (codepoint >> 6)));
        output.push_back(static_cast<char>(0x80 | (codepoint & 0x3F)));
    } else if (codepoint <= 0xFFFF) {
        output.push_back(static_cast<char>(0xE0 | (codepoint >> 12)));
        output.push_back(static_cast<char>(0x80 | ((codepoint >> 6) & 0x3F)));
        output.push_back(static_cast<char>(0x80 | (codepoint & 0x3F)));
    } else {
        output.push_back(static_cast<char>(0xF0 | (codepoint >> 18)));
        output.push_back(static_cast<char>(0x80 | ((codepoint >> 12) & 0x3F)));
        output.push_back(static_cast<char>(0x80 | ((codepoint >> 6) & 0x3F)));
        output.push_back(static_cast<char>(0x80 | (codepoint & 0x3F)));
    }
}

std::string from_java(JNIEnv * env, jstring value) {
    if (value == nullptr) return {};
    const jsize length = env->GetStringLength(value);
    const jchar * chars = env->GetStringChars(value, nullptr);
    if (chars == nullptr) return {};
    std::string result;
    result.reserve(static_cast<size_t>(length) * 3);
    for (jsize index = 0; index < length; ++index) {
        uint32_t codepoint = chars[index];
        if (codepoint >= 0xD800 && codepoint <= 0xDBFF && index + 1 < length) {
            const uint32_t low = chars[index + 1];
            if (low >= 0xDC00 && low <= 0xDFFF) {
                codepoint = 0x10000 + ((codepoint - 0xD800) << 10) + (low - 0xDC00);
                ++index;
            } else {
                codepoint = 0xFFFD;
            }
        } else if (codepoint >= 0xDC00 && codepoint <= 0xDFFF) {
            codepoint = 0xFFFD;
        }
        append_utf8(result, codepoint);
    }
    env->ReleaseStringChars(value, chars);
    return result;
}

jstring to_java(JNIEnv * env, const std::string & value) {
    std::u16string utf16;
    utf16.reserve(value.size());
    for (size_t index = 0; index < value.size();) {
        const uint8_t first = static_cast<uint8_t>(value[index]);
        uint32_t codepoint = 0xFFFD;
        size_t count = 0;
        uint32_t minimum = 0;
        if (first <= 0x7F) {
            codepoint = first;
            count = 1;
        } else if ((first & 0xE0) == 0xC0) {
            codepoint = first & 0x1F;
            count = 2;
            minimum = 0x80;
        } else if ((first & 0xF0) == 0xE0) {
            codepoint = first & 0x0F;
            count = 3;
            minimum = 0x800;
        } else if ((first & 0xF8) == 0xF0) {
            codepoint = first & 0x07;
            count = 4;
            minimum = 0x10000;
        }
        bool valid = count != 0 && index + count <= value.size();
        if (valid) {
            for (size_t offset = 1; offset < count; ++offset) {
                const uint8_t next = static_cast<uint8_t>(value[index + offset]);
                if ((next & 0xC0) != 0x80) {
                    valid = false;
                    break;
                }
                codepoint = (codepoint << 6) | (next & 0x3F);
            }
        }
        if (valid && count > 1) {
            valid = codepoint >= minimum && codepoint <= 0x10FFFF &&
                    !(codepoint >= 0xD800 && codepoint <= 0xDFFF);
        }
        if (!valid) {
            utf16.push_back(static_cast<char16_t>(0xFFFD));
            ++index;
            continue;
        }
        index += count;
        if (codepoint <= 0xFFFF) {
            utf16.push_back(static_cast<char16_t>(codepoint));
        } else {
            codepoint -= 0x10000;
            utf16.push_back(static_cast<char16_t>(0xD800 + (codepoint >> 10)));
            utf16.push_back(static_cast<char16_t>(0xDC00 + (codepoint & 0x3FF)));
        }
    }
    return env->NewString(reinterpret_cast<const jchar *>(utf16.data()),
                          static_cast<jsize>(utf16.size()));
}

size_t complete_utf8_prefix_size(const std::string & value) {
    if (value.empty()) return 0;
    size_t start = value.size() - 1;
    while (start > 0 && (static_cast<uint8_t>(value[start]) & 0xC0) == 0x80) {
        --start;
    }
    const uint8_t lead = static_cast<uint8_t>(value[start]);
    size_t expected = 1;
    if ((lead & 0xE0) == 0xC0) expected = 2;
    else if ((lead & 0xF0) == 0xE0) expected = 3;
    else if ((lead & 0xF8) == 0xF0) expected = 4;
    return value.size() - start < expected ? start : value.size();
}
}  // namespace

extern "C" JNIEXPORT jboolean JNICALL
Java_io_github_augztn_pocketlink_ssdbridge_NativeLlamaRuntime_nativeLoad(
        JNIEnv * env, jclass, jstring model_path, jint context_size, jint thread_count) {
    const std::string path = from_java(env, model_path);
    if (path.empty()) {
        throw_java(env, "A GGUF model path is required.");
        return JNI_FALSE;
    }
    if (context_size < 256 || context_size > 4096) {
        throw_java(env, "Context size must be between 256 and 4096 tokens.");
        return JNI_FALSE;
    }
    if (thread_count < 1 || thread_count > 8) {
        throw_java(env, "CPU thread count must be between 1 and 8.");
        return JNI_FALSE;
    }

    std::lock_guard<std::mutex> guard(g_runtime_mutex);
    release_runtime_locked();
    g_cancel_requested.store(false);
    std::call_once(g_backend_once, [] { llama_backend_init(); });

    llama_model_params model_params = llama_model_default_params();
    model_params.n_gpu_layers = 0;
    model_params.load_mode = LLAMA_LOAD_MODE_MMAP;

    g_model = llama_model_load_from_file(path.c_str(), model_params);
    if (g_model == nullptr) {
        throw_java(env, "llama.cpp could not load this GGUF model.");
        return JNI_FALSE;
    }

    llama_context_params context_params = llama_context_default_params();
    context_params.n_ctx = static_cast<uint32_t>(context_size);
    context_params.n_batch = static_cast<uint32_t>(context_size);
    context_params.n_ubatch = std::min<uint32_t>(256, static_cast<uint32_t>(context_size));
    context_params.n_threads = thread_count;
    context_params.n_threads_batch = thread_count;
    context_params.offload_kqv = false;

    g_context = llama_init_from_model(g_model, context_params);
    if (g_context == nullptr) {
        release_runtime_locked();
        throw_java(env, "llama.cpp could not allocate the inference context.");
        return JNI_FALSE;
    }

    __android_log_print(ANDROID_LOG_INFO, kTag, "GGUF model loaded with context=%d threads=%d",
                        context_size, thread_count);
    return JNI_TRUE;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_io_github_augztn_pocketlink_ssdbridge_NativeLlamaRuntime_nativeUnload(
        JNIEnv *, jclass) {
    std::lock_guard<std::mutex> guard(g_runtime_mutex);
    g_cancel_requested.store(true);
    const bool was_loaded = g_model != nullptr || g_context != nullptr;
    release_runtime_locked();
    return was_loaded ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT void JNICALL
Java_io_github_augztn_pocketlink_ssdbridge_NativeLlamaRuntime_nativeCancel(
        JNIEnv *, jclass) {
    g_cancel_requested.store(true);
}

extern "C" JNIEXPORT jboolean JNICALL
Java_io_github_augztn_pocketlink_ssdbridge_NativeLlamaRuntime_nativeIsLoaded(
        JNIEnv *, jclass) {
    std::lock_guard<std::mutex> guard(g_runtime_mutex);
    return g_model != nullptr && g_context != nullptr ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jstring JNICALL
Java_io_github_augztn_pocketlink_ssdbridge_NativeLlamaRuntime_nativeFormatChat(
        JNIEnv * env, jclass, jobjectArray role_values, jobjectArray content_values) {
    if (role_values == nullptr || content_values == nullptr) {
        throw_java(env, "Chat roles and contents are required.");
        return nullptr;
    }
    const jsize count = env->GetArrayLength(role_values);
    if (count < 1 || count > 64 || env->GetArrayLength(content_values) != count) {
        throw_java(env, "Between 1 and 64 matching chat messages are required.");
        return nullptr;
    }

    std::lock_guard<std::mutex> guard(g_runtime_mutex);
    if (g_model == nullptr || g_context == nullptr) {
        throw_java(env, "No Local AI model is loaded.");
        return nullptr;
    }
    const char * chat_template = llama_model_chat_template(g_model, nullptr);
    if (chat_template == nullptr || chat_template[0] == '\\0') {
        throw_java(env, "This GGUF model does not provide a default chat template.");
        return nullptr;
    }

    std::vector<std::string> roles;
    std::vector<std::string> contents;
    roles.reserve(static_cast<size_t>(count));
    contents.reserve(static_cast<size_t>(count));
    for (jsize index = 0; index < count; ++index) {
        auto role_value = static_cast<jstring>(env->GetObjectArrayElement(role_values, index));
        auto content_value = static_cast<jstring>(env->GetObjectArrayElement(content_values, index));
        roles.push_back(from_java(env, role_value));
        contents.push_back(from_java(env, content_value));
        if (role_value != nullptr) env->DeleteLocalRef(role_value);
        if (content_value != nullptr) env->DeleteLocalRef(content_value);
        if (env->ExceptionCheck()) return nullptr;
    }

    std::vector<llama_chat_message> messages;
    messages.reserve(static_cast<size_t>(count));
    size_t total_characters = 0;
    for (size_t index = 0; index < roles.size(); ++index) {
        total_characters += roles[index].size() + contents[index].size();
        messages.push_back({roles[index].c_str(), contents[index].c_str()});
    }
    if (total_characters > 32768) {
        throw_java(env, "The combined chat history is too long.");
        return nullptr;
    }

    size_t capacity = std::max<size_t>(512, total_characters * 2 + 256);
    std::vector<char> formatted(capacity);
    int32_t formatted_size = llama_chat_apply_template(
        chat_template, messages.data(), messages.size(), true,
        formatted.data(), static_cast<int32_t>(formatted.size()));
    if (formatted_size < 0) {
        throw_java(env, "llama.cpp could not apply this model's chat template.");
        return nullptr;
    }
    if (static_cast<size_t>(formatted_size) >= formatted.size()) {
        formatted.resize(static_cast<size_t>(formatted_size) + 1);
        formatted_size = llama_chat_apply_template(
            chat_template, messages.data(), messages.size(), true,
            formatted.data(), static_cast<int32_t>(formatted.size()));
    }
    if (formatted_size < 0 || static_cast<size_t>(formatted_size) > formatted.size()) {
        throw_java(env, "The formatted chat prompt exceeded its supported size.");
        return nullptr;
    }
    return to_java(env, std::string(formatted.data(), static_cast<size_t>(formatted_size)));
}

extern "C" JNIEXPORT jstring JNICALL
Java_io_github_augztn_pocketlink_ssdbridge_NativeLlamaRuntime_nativeGenerate(
        JNIEnv * env, jclass, jstring prompt_value, jint max_tokens, jobject token_callback) {
    const std::string prompt = from_java(env, prompt_value);
    if (prompt.empty()) {
        throw_java(env, "A non-empty prompt is required.");
        return nullptr;
    }
    if (max_tokens < 1 || max_tokens > 2048) {
        throw_java(env, "Maximum output tokens must be between 1 and 2048.");
        return nullptr;
    }
    if (token_callback == nullptr) {
        throw_java(env, "A token callback is required.");
        return nullptr;
    }

    std::lock_guard<std::mutex> guard(g_runtime_mutex);
    if (g_model == nullptr || g_context == nullptr) {
        throw_java(env, "No Local AI model is loaded.");
        return nullptr;
    }

    jclass callback_class = env->GetObjectClass(token_callback);
    jmethodID on_token = callback_class == nullptr
        ? nullptr
        : env->GetMethodID(callback_class, "onToken", "(Ljava/lang/String;)V");
    if (on_token == nullptr) {
        throw_java(env, "The Local AI token callback is unavailable.");
        return nullptr;
    }

    g_cancel_requested.store(false);
    const llama_vocab * vocab = llama_model_get_vocab(g_model);
    std::vector<llama_token> prompt_tokens(std::max<size_t>(prompt.size() + 16, 64));
    int32_t token_count = llama_tokenize(
        vocab, prompt.c_str(), static_cast<int32_t>(prompt.size()),
        prompt_tokens.data(), static_cast<int32_t>(prompt_tokens.size()), true, false);
    if (token_count < 0) {
        prompt_tokens.resize(static_cast<size_t>(-token_count));
        token_count = llama_tokenize(
            vocab, prompt.c_str(), static_cast<int32_t>(prompt.size()),
            prompt_tokens.data(), static_cast<int32_t>(prompt_tokens.size()), true, false);
    }
    if (token_count <= 0) {
        throw_java(env, "The prompt could not be tokenized.");
        return nullptr;
    }
    prompt_tokens.resize(static_cast<size_t>(token_count));
    if (token_count >= static_cast<int32_t>(llama_n_ctx(g_context))) {
        throw_java(env, "The prompt exceeds the loaded model context window.");
        return nullptr;
    }

    llama_memory_clear(llama_get_memory(g_context), true);
    llama_sampler_chain_params sampler_params = llama_sampler_chain_default_params();
    llama_sampler * sampler = llama_sampler_chain_init(sampler_params);
    if (sampler == nullptr) {
        throw_java(env, "Could not initialize the token sampler.");
        return nullptr;
    }
    llama_sampler_chain_add(sampler, llama_sampler_init_top_k(40));
    llama_sampler_chain_add(sampler, llama_sampler_init_temp(0.7f));
    llama_sampler_chain_add(sampler, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));

    llama_batch batch = llama_batch_get_one(prompt_tokens.data(), token_count);
    if (llama_decode(g_context, batch) != 0) {
        llama_sampler_free(sampler);
        throw_java(env, "The model rejected the prompt during evaluation.");
        return nullptr;
    }

    std::string output;
    std::string pending_utf8;
    std::vector<char> piece(256);
    for (int32_t index = 0; index < max_tokens && !g_cancel_requested.load(); ++index) {
        llama_token token = llama_sampler_sample(sampler, g_context, -1);
        if (llama_vocab_is_eog(vocab, token)) break;

        int32_t piece_size = llama_token_to_piece(vocab, token, piece.data(),
                                                   static_cast<int32_t>(piece.size()), 0, false);
        if (piece_size < 0) {
            piece.resize(static_cast<size_t>(-piece_size));
            piece_size = llama_token_to_piece(vocab, token, piece.data(),
                                               static_cast<int32_t>(piece.size()), 0, false);
        }
        if (piece_size > 0) {
            const std::string text(piece.data(), static_cast<size_t>(piece_size));
            output.append(text);
            pending_utf8.append(text);
            const size_t complete_size = complete_utf8_prefix_size(pending_utf8);
            if (complete_size > 0) {
                const std::string complete_piece = pending_utf8.substr(0, complete_size);
                pending_utf8.erase(0, complete_size);
                jstring java_piece = to_java(env, complete_piece);
                if (java_piece != nullptr) {
                    env->CallVoidMethod(token_callback, on_token, java_piece);
                    env->DeleteLocalRef(java_piece);
                }
                if (env->ExceptionCheck()) {
                    llama_sampler_free(sampler);
                    return nullptr;
                }
            }
        }

        if (g_cancel_requested.load()) break;
        batch = llama_batch_get_one(&token, 1);
        if (llama_decode(g_context, batch) != 0) {
            llama_sampler_free(sampler);
            throw_java(env, "Model generation failed during token evaluation.");
            return nullptr;
        }
    }

    if (!pending_utf8.empty()) {
        jstring final_piece = to_java(env, pending_utf8);
        if (final_piece != nullptr) {
            env->CallVoidMethod(token_callback, on_token, final_piece);
            env->DeleteLocalRef(final_piece);
        }
        if (env->ExceptionCheck()) {
            llama_sampler_free(sampler);
            return nullptr;
        }
    }
    llama_sampler_free(sampler);
    return to_java(env, output);
}
