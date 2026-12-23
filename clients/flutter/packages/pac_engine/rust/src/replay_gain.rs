//! Bounded ReplayGain parsing shared by PAC container readers.

/// Parse a ReplayGain gain string. Values outside the supported metadata range
/// are ignored rather than allowed to create unbounded pipeline amplification.
pub fn parse_replay_gain_db(value: &str) -> Option<f64> {
    let value = value.trim();
    let value = value
        .strip_suffix("dB")
        .or_else(|| value.strip_suffix("db"))
        .unwrap_or(value)
        .trim();
    let gain = value.parse::<f64>().ok()?;
    (gain.is_finite() && (-60.0..=12.0).contains(&gain)).then_some(gain)
}

/// Read ReplayGain TXXX frames from an ID3v2.3/v2.4 chunk. Unsupported ID3
/// features are ignored; malformed metadata never invalidates the audio stream.
pub fn replay_gain_from_id3(data: &[u8]) -> Option<f64> {
    if data.len() < 10 || &data[..3] != b"ID3" || !matches!(data[3], 3 | 4) {
        return None;
    }
    const MAX_ID3_METADATA_BYTES: usize = 1024 * 1024;
    if data.len() > MAX_ID3_METADATA_BYTES {
        return None;
    }
    let version = data[3];
    let flags = data[5];
    // Unsynchronised, compressed, or encrypted tag layouts need a full ID3
    // implementation. Skip them rather than misreading frame boundaries.
    if flags & 0xe0 != 0 {
        return None;
    }
    let tag_size = syncsafe_u32(&data[6..10])? as usize;
    let tag_end = 10usize.checked_add(tag_size)?;
    if tag_end > data.len() {
        return None;
    }
    let mut cursor = 10usize;

    let mut track = None;
    let mut album = None;
    while cursor.checked_add(10)? <= tag_end {
        let header = &data[cursor..cursor + 10];
        if header[..4] == [0, 0, 0, 0] {
            break;
        }
        if !header[..4].iter().all(|b| b.is_ascii_alphanumeric()) {
            break;
        }
        let frame_size = if version == 4 {
            syncsafe_u32(&header[4..8])? as usize
        } else {
            u32::from_be_bytes(header[4..8].try_into().ok()?) as usize
        };
        let frame_start = cursor + 10;
        let frame_end = frame_start.checked_add(frame_size)?;
        if frame_end > tag_end {
            break;
        }
        let frame_flags = u16::from_be_bytes([header[8], header[9]]);
        if &header[..4] == b"TXXX" && frame_flags == 0 && frame_size > 1 {
            if let Some((description, value)) = decode_txxx(&data[frame_start..frame_end]) {
                let target = match description.trim().to_ascii_lowercase().as_str() {
                    "replaygain_track_gain" | "replay_gain_track_gain" => Some(&mut track),
                    "replaygain_album_gain" | "replay_gain_album_gain" => Some(&mut album),
                    _ => None,
                };
                if let Some(target) = target {
                    if target.is_none() {
                        *target = parse_replay_gain_db(&value);
                    }
                }
            }
        }
        cursor = frame_end;
    }
    track.or(album)
}

fn syncsafe_u32(bytes: &[u8]) -> Option<u32> {
    if bytes.len() != 4 || bytes.iter().any(|byte| byte & 0x80 != 0) {
        return None;
    }
    Some(
        (u32::from(bytes[0]) << 21)
            | (u32::from(bytes[1]) << 14)
            | (u32::from(bytes[2]) << 7)
            | u32::from(bytes[3]),
    )
}

fn decode_txxx(frame: &[u8]) -> Option<(String, String)> {
    let encoding = *frame.first()?;
    let body = &frame[1..];
    let text = match encoding {
        0 => body
            .iter()
            .map(|byte| char::from(*byte))
            .collect::<String>(),
        3 => String::from_utf8_lossy(body).into_owned(),
        1 | 2 => {
            let little_endian = if encoding == 1 {
                body.starts_with(&[0xff, 0xfe])
            } else {
                false
            };
            let body = if encoding == 1
                && (body.starts_with(&[0xff, 0xfe]) || body.starts_with(&[0xfe, 0xff]))
            {
                &body[2..]
            } else {
                body
            };
            let units = body
                .chunks_exact(2)
                .map(|pair| {
                    if little_endian {
                        u16::from_le_bytes([pair[0], pair[1]])
                    } else {
                        u16::from_be_bytes([pair[0], pair[1]])
                    }
                })
                .collect::<Vec<_>>();
            String::from_utf16_lossy(&units)
        }
        _ => return None,
    };
    let (description, value) = text.split_once('\0')?;
    Some((description.to_owned(), value.trim_matches('\0').to_owned()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn syncsafe(value: usize) -> [u8; 4] {
        [
            ((value >> 21) & 0x7f) as u8,
            ((value >> 14) & 0x7f) as u8,
            ((value >> 7) & 0x7f) as u8,
            (value & 0x7f) as u8,
        ]
    }

    fn txxx_frame(description: &str, value: &str) -> Vec<u8> {
        let mut payload = vec![3];
        payload.extend_from_slice(description.as_bytes());
        payload.push(0);
        payload.extend_from_slice(value.as_bytes());
        let mut frame = b"TXXX".to_vec();
        frame.extend_from_slice(&syncsafe(payload.len()));
        frame.extend_from_slice(&[0, 0]);
        frame.extend_from_slice(&payload);
        frame
    }

    fn id3(frames: Vec<u8>) -> Vec<u8> {
        let mut tag = b"ID3".to_vec();
        tag.extend_from_slice(&[4, 0, 0]);
        tag.extend_from_slice(&syncsafe(frames.len()));
        tag.extend_from_slice(&frames);
        tag
    }

    #[test]
    fn parses_track_gain_before_album_gain() {
        let mut frames = txxx_frame("ARTIST", "PocketLink");
        frames.extend(txxx_frame("REPLAYGAIN_ALBUM_GAIN", "-8 dB"));
        frames.extend(txxx_frame("REPLAYGAIN_TRACK_GAIN", "-3.25 dB"));
        assert_eq!(replay_gain_from_id3(&id3(frames)), Some(-3.25));
    }

    #[test]
    fn falls_back_to_album_gain_and_ignores_invalid_values() {
        let mut frames = txxx_frame("REPLAYGAIN_TRACK_GAIN", "NaN");
        frames.extend(txxx_frame("REPLAYGAIN_ALBUM_GAIN", "-7.5 dB"));
        assert_eq!(replay_gain_from_id3(&id3(frames)), Some(-7.5));
    }

    #[test]
    fn rejects_malformed_and_unsupported_id3_without_failing_audio() {
        assert_eq!(replay_gain_from_id3(b"not id3"), None);
        let frames = txxx_frame("REPLAYGAIN_TRACK_GAIN", "4 dB");
        let mut unsupported = id3(frames.clone());
        unsupported[5] = 0x80;
        assert_eq!(replay_gain_from_id3(&unsupported), None);
        let mut extended = id3(frames.clone());
        extended[5] = 0x40;
        assert_eq!(replay_gain_from_id3(&extended), None);
        let mut truncated = id3(frames.clone());
        truncated[9] = truncated[9].saturating_add(1);
        assert_eq!(replay_gain_from_id3(&truncated), None);
        assert_eq!(parse_replay_gain_db("12.01 dB"), None);
    }
}
