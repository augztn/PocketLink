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
use std::io::{Read, Seek, SeekFrom};
use std::os::fd::FromRawFd;
use std::panic::{catch_unwind, AssertUnwindSafe};
use symphonia::core::io::MediaSource;

struct BoundedFdSource {
    file: File,
    start: u64,
    length: u64,
    position: u64,
}

impl BoundedFdSource {
    fn new(mut file: File, offset: u64, length: i64) -> Result<Self, String> {
        let file_end = file
            .seek(SeekFrom::End(0))
            .map_err(|error| format!("PAC requires a seekable file descriptor: {error}"))?;
        if offset > file_end {
            return Err("PAC file descriptor offset exceeds the source length.".into());
        }
        let bounded_length = if length == -1 {
            file_end - offset
        } else {
            let length = u64::try_from(length).map_err(|_| {
                "PAC file descriptor length must be non-negative or unknown.".to_string()
            })?;
            let end = offset
                .checked_add(length)
                .ok_or_else(|| "PAC file descriptor range overflow.".to_string())?;
            if end > file_end {
                return Err("PAC file descriptor range exceeds the source length.".into());
            }
            length
        };
        file.seek(SeekFrom::Start(offset))
            .map_err(|error| format!("PAC could not position the file descriptor: {error}"))?;
        Ok(Self {
            file,
            start: offset,
            length: bounded_length,
            position: 0,
        })
    }
}

impl Read for BoundedFdSource {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        if self.position >= self.length || buffer.is_empty() {
            return Ok(0);
        }
        let remaining = (self.length - self.position).min(buffer.len() as u64) as usize;
        let read = self.file.read(&mut buffer[..remaining])?;
        self.position += read as u64;
        Ok(read)
    }
}

impl Seek for BoundedFdSource {
    fn seek(&mut self, from: SeekFrom) -> std::io::Result<u64> {
        let target = match from {
            SeekFrom::Start(position) => i128::from(position),
            SeekFrom::Current(delta) => i128::from(self.position) + i128::from(delta),
            SeekFrom::End(delta) => i128::from(self.length) + i128::from(delta),
        };
        if target < 0 || target > i128::from(self.length) {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "seek is outside the bounded PAC source",
            ));
        }
        let position = target as u64;
        let absolute = self.start.checked_add(position).ok_or_else(|| {
            std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "PAC source offset overflow",
            )
        })?;
        self.file.seek(SeekFrom::Start(absolute))?;
        self.position = position;
        Ok(position)
    }
}

impl MediaSource for BoundedFdSource {
    fn is_seekable(&self) -> bool {
        true
    }

    fn byte_len(&self) -> Option<u64> {
        Some(self.length)
    }
}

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
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeOpenFd(
    mut env: JNIEnv<'_>,
    _this: JObject<'_>,
    fd: jint,
    offset: jlong,
    length: jlong,
) -> jlong {
    let result = catch_unwind(AssertUnwindSafe(|| -> Result<jlong, String> {
        if fd < 0 {
            return Err("PAC received an invalid file descriptor.".into());
        }
        // Ownership transfers from ParcelFileDescriptor.detachFd() to this call.
        let file = unsafe { File::from_raw_fd(fd) };
        let offset = u64::try_from(offset)
            .map_err(|_| "PAC file descriptor offset must be non-negative.".to_string())?;
        let source = BoundedFdSource::new(file, offset, length)?;
        let source = open_audio_reader(source)
            .map_err(|error| format!("PAC could not decode this file descriptor: {error}"))?;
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
                "PAC native decoder failed while opening the file descriptor.",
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

#[cfg(test)]
mod dsdiff_jni_tests {
    use super::*;
    use std::io::Cursor;

    fn chunk(id: &[u8; 4], payload: &[u8], output: &mut Vec<u8>) {
        output.extend_from_slice(id);
        output.extend_from_slice(&(payload.len() as u64).to_be_bytes());
        output.extend_from_slice(payload);
        if payload.len() & 1 != 0 {
            output.push(0);
        }
    }

    fn stereo_dsdiff() -> Vec<u8> {
        let mut properties = b"SND ".to_vec();
        chunk(b"FS  ", &2_822_400u32.to_be_bytes(), &mut properties);
        let mut channels = 2u16.to_be_bytes().to_vec();
        channels.extend_from_slice(b"L   R   ");
        chunk(b"CHNL", &channels, &mut properties);
        let mut compression = b"DSD ".to_vec();
        compression.push(0);
        chunk(b"CMPR", &compression, &mut properties);

        let mut body = Vec::new();
        chunk(b"PROP", &properties, &mut body);
        chunk(b"DSD ", &[0xff; 64], &mut body);
        let mut file = b"FRM8".to_vec();
        file.extend_from_slice(&((4 + body.len()) as u64).to_be_bytes());
        file.extend_from_slice(b"DSD ");
        file.extend_from_slice(&body);
        file
    }

    #[test]
    fn dsdiff_native_source_emits_bounded_s32_pcm_and_reports_non_seekability() {
        let reader: Box<dyn ReadSeek> = Box::new(Cursor::new(stereo_dsdiff()));
        let stream = DsdiffStream::open(reader).unwrap();
        let mut source = DecoderSource::Dsdiff(DsdiffPcmDecoder::from_stream(stream).unwrap());

        assert_eq!(source.format().sample_rate_hz, 44_100);
        assert_eq!(source.format().channels(), 2);
        assert_eq!(source.format().encoding, SampleEncoding::PcmS32Le);
        assert!(source.has_known_duration());
        assert_eq!(source.total_frames(), 4);

        let mut first = [0u8; 16];
        let mut second = [0u8; 16];
        assert_eq!(source.read_frames(&mut first).unwrap(), 2);
        assert_eq!(source.read_frames(&mut second).unwrap(), 2);
        assert_eq!(source.position_frames(), 4);
        assert_eq!(source.read_frames(&mut second).unwrap(), 0);
        assert!(source.seek_frame(0).is_err());
    }
}

#[cfg(test)]
mod fd_source_tests {
    use super::BoundedFdSource;
    use std::fs::{File, OpenOptions};
    use std::io::{Read, Seek, SeekFrom, Write};
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temporary_file() -> (std::path::PathBuf, File) {
        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("system clock must be after the Unix epoch")
            .as_nanos();
        let path =
            std::env::temp_dir().join(format!("pac-fd-source-{}-{nonce}.bin", std::process::id()));
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create_new(true)
            .open(&path)
            .expect("temporary source file must be created");
        (path, file)
    }

    #[test]
    fn descriptor_source_reads_and_seeks_only_inside_asset_range() {
        let (path, mut file) = temporary_file();
        file.write_all(b"prefixPAYLOADsuffix").unwrap();
        file.seek(SeekFrom::Start(0)).unwrap();

        let mut source = BoundedFdSource::new(file, 6, 7).unwrap();
        let mut contents = Vec::new();
        source.read_to_end(&mut contents).unwrap();
        assert_eq!(contents, b"PAYLOAD");

        source.seek(SeekFrom::Start(2)).unwrap();
        let mut tail = [0; 5];
        assert_eq!(source.read(&mut tail).unwrap(), 5);
        assert_eq!(&tail, b"YLOAD");
        assert_eq!(source.read(&mut tail).unwrap(), 0);
        assert!(source.seek(SeekFrom::Start(8)).is_err());

        drop(source);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn descriptor_source_rejects_ranges_outside_file() {
        let (path, file) = temporary_file();
        file.set_len(8).unwrap();
        assert!(BoundedFdSource::new(file, 7, 2).is_err());
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn descriptor_source_derives_length_when_provider_reports_unknown_length() {
        let (path, mut file) = temporary_file();
        file.write_all(b"0123456789").unwrap();
        let mut source = BoundedFdSource::new(file, 3, -1).unwrap();
        let mut contents = Vec::new();
        source.read_to_end(&mut contents).unwrap();
        assert_eq!(contents, b"3456789");
        drop(source);
        std::fs::remove_file(path).unwrap();
    }
}
