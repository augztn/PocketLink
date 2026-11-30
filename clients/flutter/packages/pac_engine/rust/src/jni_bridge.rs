//! JNI boundary for the Android PAC decoder.
//!
//! File I/O and decoding remain on the native side. PCM is written directly
//! into a caller-owned direct ByteBuffer; it never crosses a Flutter channel.

use crate::decoder::open_audio_reader;
use crate::source::PcmSource;
use jni::objects::{JByteBuffer, JObject, JString};
use jni::sys::{jboolean, jint, jlong};
use jni::JNIEnv;
use std::fs::File;
use std::panic::{catch_unwind, AssertUnwindSafe};

struct DecoderHandle {
    source: crate::decoder::AudioSource<'static>,
}

fn throw(env: &mut JNIEnv<'_>, message: impl AsRef<str>) {
    let _ = env.throw_new("java/lang/IllegalStateException", message.as_ref());
}

fn with_decoder<T>(
    env: &mut JNIEnv<'_>,
    handle: jlong,
    operation: impl FnOnce(&mut DecoderHandle) -> Result<T, String>,
) -> Option<T> {
    if handle == 0 {
        throw(env, "PAC decoder is closed.");
        return None;
    }
    let result = catch_unwind(AssertUnwindSafe(|| {
        // Handles are created by nativeOpen and released exactly once by nativeClose.
        let decoder = unsafe { &mut *(handle as *mut DecoderHandle) };
        operation(decoder)
    }));
    match result {
        Ok(Ok(value)) => Some(value),
        Ok(Err(error)) => {
            throw(env, error);
            None
        }
        Err(_) => {
            throw(env, "PAC native decoder failed unexpectedly.");
            None
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeOpen(
    mut env: JNIEnv<'_>,
    _this: JObject<'_>,
    path: JString<'_>,
) -> jlong {
    let result = catch_unwind(AssertUnwindSafe(|| -> Result<jlong, String> {
        let path: String = env
            .get_string(&path)
            .map_err(|error| error.to_string())?
            .into();
        if path.trim().is_empty() {
            return Err("PAC requires a non-empty local file path.".into());
        }
        let file = File::open(&path)
            .map_err(|error| format!("Could not open the selected audio file: {error}"))?;
        let source = open_audio_reader(file)
            .map_err(|error| format!("PAC could not decode this audio file: {error}"))?;
        Ok(Box::into_raw(Box::new(DecoderHandle { source })) as jlong)
    }));
    match result {
        Ok(Ok(handle)) => handle,
        Ok(Err(error)) => {
            throw(&mut env, error);
            0
        }
        Err(_) => {
            throw(
                &mut env,
                "PAC native decoder failed while opening the file.",
            );
            0
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeSampleRate(
    mut env: JNIEnv<'_>,
    _this: JObject<'_>,
    handle: jlong,
) -> jint {
    with_decoder(&mut env, handle, |decoder| {
        Ok(decoder.source.format().sample_rate_hz as jint)
    })
    .unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeChannelCount(
    mut env: JNIEnv<'_>,
    _this: JObject<'_>,
    handle: jlong,
) -> jint {
    with_decoder(&mut env, handle, |decoder| {
        Ok(decoder.source.format().channels() as jint)
    })
    .unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeEncoding(
    mut env: JNIEnv<'_>,
    _this: JObject<'_>,
    handle: jlong,
) -> jint {
    with_decoder(&mut env, handle, |decoder| {
        use crate::SampleEncoding::*;
        Ok(match decoder.source.format().encoding {
            PcmS16Le => 2,
            Pcm24LePacked => 3,
            PcmS32Le => 4,
        })
    })
    .unwrap_or(0)
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeDurationFrames(
    mut env: JNIEnv<'_>,
    _this: JObject<'_>,
    handle: jlong,
) -> jlong {
    with_decoder(&mut env, handle, |decoder| {
        i64::try_from(decoder.source.total_frames())
            .map_err(|_| "Audio duration exceeds the Android frame counter.".to_string())
    })
    .unwrap_or(0) as jlong
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeHasKnownDuration(
    mut env: JNIEnv<'_>,
    _this: JObject<'_>,
    handle: jlong,
) -> jboolean {
    with_decoder(&mut env, handle, |decoder| {
        Ok(decoder.source.has_known_duration())
    })
    .unwrap_or(false) as jboolean
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeRead(
    mut env: JNIEnv<'_>,
    _this: JObject<'_>,
    handle: jlong,
    buffer: JObject<'_>,
    max_bytes: jint,
) -> jint {
    let buffer = JByteBuffer::from(buffer);
    let address = match env.get_direct_buffer_address(&buffer) {
        Ok(address) if !address.is_null() => address,
        _ => {
            throw(&mut env, "PAC PCM output requires a direct ByteBuffer.");
            return -1;
        }
    };
    let capacity = match env.get_direct_buffer_capacity(&buffer) {
        Ok(capacity) => capacity,
        Err(error) => {
            throw(
                &mut env,
                format!("Could not inspect the PAC PCM buffer: {error}"),
            );
            return -1;
        }
    };
    if max_bytes <= 0 || max_bytes as usize > capacity {
        throw(&mut env, "PAC PCM buffer length is invalid.");
        return -1;
    }
    with_decoder(&mut env, handle, |decoder| {
        let format = decoder.source.format();
        let frame_bytes = format
            .bytes_per_frame()
            .map_err(|error| error.to_string())?;
        let length = max_bytes as usize;
        if length % frame_bytes != 0 {
            return Err("PAC PCM buffer must contain complete sample frames.".into());
        }
        let output = unsafe { std::slice::from_raw_parts_mut(address, length) };
        let frames = decoder
            .source
            .read_frames(output)
            .map_err(|error| error.to_string())?;
        let bytes = frames
            .checked_mul(frame_bytes)
            .ok_or_else(|| "PAC PCM byte count overflow.".to_string())?;
        jint::try_from(bytes)
            .map_err(|_| "PAC PCM block exceeds Android buffer limits.".to_string())
    })
    .unwrap_or(-1)
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeSeek(
    mut env: JNIEnv<'_>,
    _this: JObject<'_>,
    handle: jlong,
    frame: jlong,
) -> jboolean {
    with_decoder(&mut env, handle, |decoder| {
        let frame = u64::try_from(frame)
            .map_err(|_| "PAC seek position must be non-negative.".to_string())?;
        decoder
            .source
            .seek_frame(frame)
            .map_err(|error| error.to_string())?;
        Ok(true)
    })
    .unwrap_or(false) as jboolean
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeClose(
    _env: JNIEnv<'_>,
    _this: JObject<'_>,
    handle: jlong,
) {
    if handle != 0 {
        // Ownership is transferred by nativeOpen and consumed exactly once here.
        unsafe {
            drop(Box::from_raw(handle as *mut DecoderHandle));
        }
    }
}
