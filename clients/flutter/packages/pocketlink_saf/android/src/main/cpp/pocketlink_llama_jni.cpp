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

std::string from_java(JNIEnv * env, jstring value) {
    if (value == nullptr) return {};
    const char * chars = env->GetStringUTFChars(value, nullptr);
    if (chars == nullptr) return {};
    std::string result(chars);
    env->ReleaseStringUTFChars(value, chars);
    return result;
}

jstring to_java(JNIEnv * env, const std::string & value) {
    std::u16string utf16;
    utf16.reserve(value.size());
    for (size_t i = 0; i < value.size();) {
        const uint8_t first = static_cast<uint8_t>(value[i++]);
        uint32_t codepoint = first;
        size_t continuation = 0;
        if ((first & 0xE0) == 0xC0) {
            codepoint = first & 0x1F;
            continuation = 1;
        } else if ((first & 0xF0) == 0xE0) {
            codepoint = first & 0x0F;
            continuation = 2;
        } else if ((first & 0xF8) == 0xF0) {
            codepoint = first & 0x07;
            continuation = 3;
        }
        for (size_t j = 0; j < continuation && i < value.size(); ++j) {
            codepoint = (codepoint << 6) | (static_cast<uint8_t>(value[i++]) & 0x3F);
        }
        if (codepoint <= 0xFFFF) {
            utf16.push_back(static_cast<char16_t>(codepoint));
        } else if (codepoint <= 0x10FFFF) {
            codepoint -= 0x10000;
            utf16.push_back(static_cast<char16_t>(0xD800 + (codepoint >> 10)));
            utf16.push_back(static_cast<char16_t>(0xDC00 + (codepoint & 0x3FF)));
        } else {
            utf16.push_back(static_cast<char16_t>(0xFFFD));
        }
    }
    return env->NewString(reinterpret_cast<const jchar *>(utf16.data()),
                          static_cast<jsize>(utf16.size()));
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
            jstring java_piece = to_java(env, text);
            if (java_piece != nullptr) {
                env->CallVoidMethod(token_callback, on_token, java_piece);
                env->DeleteLocalRef(java_piece);
            }
            if (env->ExceptionCheck()) {
                llama_sampler_free(sampler);
                return nullptr;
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

    llama_sampler_free(sampler);
    return to_java(env, output);
}
