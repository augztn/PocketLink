import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/settings/app_settings.dart';

import '../../core/widgets/pocketlink_app_bar.dart';
import '../media/audio_output_status.dart';
import '../media/persistent_audio_player.dart';
import 'widgets/settings_components.dart';

class AudioOutputSettingsScreen extends StatefulWidget {
  const AudioOutputSettingsScreen({super.key});

  @override
  State<AudioOutputSettingsScreen> createState() => _AudioOutputSettingsScreenState();
}

class _AudioOutputSettingsScreenState extends State<AudioOutputSettingsScreen> {
  AudioOutputStatus? _status;
  AudioEngineOutputStatus? _engine;
  bool _loading = true;
  bool _requesting = false;
  bool _changingDriver = false;
  String? _message;
  StreamSubscription<AudioOutputStatus>? _audioOutputSubscription;

  @override
  void initState() {
    super.initState();
    _audioOutputSubscription = AudioOutputStatus.changes.listen((status) {
      if (!mounted) return;
      setState(() => _status = status);
    });
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (mounted) setState(() => _loading = true);
    final results = await Future.wait<Object?>([
      AudioOutputStatus.read(),
      AudioEngineOutputStatus.readFromMpvPlayer(PersistentAudioPlayer.instance.player),
    ]);
    if (!mounted) return;
    setState(() {
      _status = results[0] as AudioOutputStatus?;
      _engine = results[1] as AudioEngineOutputStatus;
      _loading = false;
    });
  }

  Future<void> _selectDriver(String mode) async {
    if (_changingDriver) return;
    setState(() {
      _changingDriver = true;
      _message = null;
    });
    final result = await PersistentAudioPlayer.instance.setAudioOutputDriver(mode);
    if (!mounted) return;
    setState(() {
      _changingDriver = false;
      _message = result.reason;
    });
    await _refresh();
  }

  Future<void> _requestProfile(AudioOutputFormat profile) async {
    final status = _status;
    final deviceId = status?.expectedDeviceId;
    final encoding = profile.encoding;
    if (status == null || deviceId == null || encoding == null || profile.channelCount == null) {
      setState(() => _message = 'Android did not provide enough information to request this profile.');
      return;
    }
    setState(() {
      _requesting = true;
      _message = null;
    });
    final result = await AudioOutputStatus.setBitPerfectPreference(
      deviceId: deviceId,
      sampleRateHz: profile.sampleRateHz,
      encoding: encoding,
      channelCount: profile.channelCount!,
    );
    if (!mounted) return;
    setState(() {
      _requesting = false;
      _message = result.success
          ? 'Android accepted the mixer preference. This does not verify the physical DAC output.'
          : result.reason;
    });
    await _refresh();
  }

  Future<void> _clearPreference() async {
    final deviceId = _status?.expectedDeviceId;
    if (deviceId == null) return;
    setState(() {
      _requesting = true;
      _message = null;
    });
    final result = await AudioOutputStatus.clearBitPerfectPreference(deviceId: deviceId);
    if (!mounted) return;
    setState(() {
      _requesting = false;
      _message = result.success ? 'Android mixer preference cleared.' : result.reason;
    });
    await _refresh();
  }

  String _format(AudioOutputFormat format) {
    final rate = format.sampleRateHz % 1000 == 0
        ? '${format.sampleRateHz ~/ 1000} kHz'
        : '${(format.sampleRateHz / 1000).toStringAsFixed(1)} kHz';
    return '${format.encoding ?? '${format.bitDepth}-bit PCM'} · $rate · ${format.channelCount ?? '—'} ch';
  }

  String _usbIdLabel(AudioOutputStatus status) {
    final vendor = status.usbVendorId?.toRadixString(16).padLeft(4, '0').toUpperCase();
    final product = status.usbProductId?.toRadixString(16).padLeft(4, '0').toUpperCase();
    return '$vendor:$product';
  }

  Widget _value(String title, String value) => ListTile(
        title: Text(title),
        subtitle: Text(value),
        dense: true,
      );

  @override
  void dispose() {
    unawaited(_audioOutputSubscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final profiles = status?.bitPerfectProfiles ?? const <AudioOutputFormat>[];
    final expectedUsb = status?.expectedIsUsbDac == true;
    final preferred = status?.isBitPerfectPreferenceSet == true;
    return Scaffold(
      appBar: PocketLinkAppBar(
        title: const Text('Audio Lab', style: TextStyle(fontSize: 20)),
        actions: [
          PocketLinkAppBarAction(
            label: 'Refresh audio devices',
            icon: Icons.refresh_rounded,
            onPressed: _loading ? null : _refresh,
          ),
        ],
      ),
      body: ListView(
        padding: settingsListPadding(context),
        children: [
          const Text(
            'Output device and format capabilities reported by Android. A supported or requested mode is not proof of bit-perfect playback.',
          ),
          const SizedBox(height: 18),
          SettingsSectionHeader('Output device'),
          SettingsGroupCard(children: [
            ListTile(
              leading: Icon(
                expectedUsb ? Icons.usb_rounded : Icons.headphones_rounded,
                color: expectedUsb ? Theme.of(context).colorScheme.primary : null,
              ),
              title: Text(
                _loading
                    ? 'Checking connected devices…'
                    : (status?.expectedDeviceName ??
                        (status?.usbDacAvailable == true
                            ? (status?.usbDacCandidateName ?? 'USB DAC connected')
                            : 'No external USB DAC detected')),
              ),
              subtitle: Text(
                status?.expectedRoute ??
                    (status?.usbDacAvailable == true
                        ? 'USB DAC detected; active media route cannot be confirmed on this Android version'
                        : 'Android media route unavailable'),
              ),
              trailing: _loading
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(expectedUsb ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded),
            ),
            if (status != null) ...[
              const Divider(height: 1),
              _value('Supported sample rates', status.sampleRateLabel),
              _value('Supported bit depths', status.bitDepthLabel),
              _value('PCM encodings', status.encodingLabel),
              _value('Channel counts', status.channelCountLabel),
            ],
          ]),
          if (status?.usbDacAvailable == true) ...[
            const SizedBox(height: 20),
            SettingsSectionHeader('USB DAC identification'),
            SettingsGroupCard(children: [
              if (status?.usbManufacturer != null)
                _value('Manufacturer', status!.usbManufacturer!),
              if (status?.usbVendorId != null && status?.usbProductId != null)
                _value(
                  'USB vendor / product ID',
                  _usbIdLabel(status!),
                ),
              if (status?.usbUacVersion != null)
                _value('USB Audio Class', 'UAC ${status!.usbUacVersion}'),
              if (status?.usbAudioInterfaceCount != null)
                _value('Audio interfaces', '${status!.usbAudioInterfaceCount}'),
              if (status?.usbStreamingInterfaceCount != null)
                _value('Streaming interfaces', '${status!.usbStreamingInterfaceCount}'),
              if (status?.usbStreamingEndpointCount != null)
                _value('Streaming endpoints', '${status!.usbStreamingEndpointCount}'),
              if (status?.usbMaxPowerMa != null)
                _value('USB declared power', '${status!.usbMaxPowerMa} mA'),
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Read from Android USB descriptors. This identifies the DAC but does not mean PocketLink has exclusive access or is streaming directly to it.',
                ),
              ),
            ]),
          ],
          const SizedBox(height: 20),
          SettingsSectionHeader('Playback driver'),
          SettingsGroupCard(children: [
            RadioListTile<String>(
              value: 'system',
              groupValue: defaultTargetPlatform == TargetPlatform.android
                  ? AppSettings.instance.audioOutputDriver
                  : 'system',
              onChanged: _changingDriver ? null : (value) {
                if (value != null) _selectDriver(value);
              },
              title: const Text('System output'),
              subtitle: Text(
                defaultTargetPlatform == TargetPlatform.android
                    ? 'Android AudioTrack · system-managed routing'
                    : 'Automatic platform output driver',
              ),
            ),
            if (defaultTargetPlatform == TargetPlatform.android)
              RadioListTile<String>(
                value: 'aaudio',
                groupValue: AppSettings.instance.audioOutputDriver,
                onChanged: _changingDriver ||
                        (_status?.androidApi != null && _status!.androidApi! < 26)
                    ? null
                    : (value) {
                        if (value != null) _selectDriver(value);
                      },
                title: const Text('AAudio · low latency'),
                subtitle: const Text(
                  'Android 8+ native output. Low-latency and exclusive access depend on device support.',
                ),
              ),
            if (_changingDriver)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: LinearProgressIndicator(),
              ),
            if (_engine?.driver != null)
              ListTile(
                title: const Text('Active engine driver'),
                subtitle: Text(_engine!.driver!),
                dense: true,
              ),
          ]),
          SettingsSectionHeader('Android bit-perfect preference'),
          SettingsGroupCard(children: [
            ListTile(
              leading: const Icon(Icons.tune_rounded),
              title: Text(preferred ? 'Mixer preference requested' : 'No bit-perfect preference requested'),
              subtitle: Text(status?.bitPerfectProfileLabel ?? 'Android audio capability information unavailable'),
              trailing: preferred ? const Icon(Icons.check_circle_outline_rounded) : null,
            ),
            if (profiles.isNotEmpty) ...[
              const Divider(height: 1),
              for (final profile in profiles)
                ListTile(
                  title: Text(_format(profile)),
                  subtitle: const Text('Android-reported bit-perfect mixer profile'),
                  trailing: _requesting
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.chevron_right_rounded),
                  onTap: _requesting || _changingDriver || _engine?.driver == 'aaudio' || !expectedUsb || profile.encoding == null || profile.channelCount == null
                      ? null
                      : () => _requestProfile(profile),
                ),
            ],
            if (_engine?.driver == 'aaudio')
              const ListTile(
                title: Text('AudioTrack mixer profile not applied'),
                subtitle: Text('Android preferred mixer attributes target the AudioTrack path, not the AAudio driver.'),
              ),
            if (preferred)
              ListTile(
                title: const Text('Clear mixer preference'),
                leading: const Icon(Icons.clear_rounded),
                onTap: _requesting ? null : _clearPreference,
              ),
            if (status != null && status.bitPerfectProfiles == null)
              const ListTile(
                title: Text('Unavailable on this Android version'),
                subtitle: Text('Android does not expose preferred mixer profiles on this API level.'),
              ),
            if (status?.bitPerfectProfiles?.isEmpty == true)
              const ListTile(
                title: Text('No compatible profile reported'),
                subtitle: Text('Android did not advertise a bit-perfect mixer profile for this output.'),
              ),
          ]),
          if (_message != null) ...[
            const SizedBox(height: 12),
            Text(_message!, style: Theme.of(context).textTheme.bodyMedium),
          ],
          const SizedBox(height: 20),
          SettingsSectionHeader('Playback engine output'),
          SettingsGroupCard(children: [
            _value('Output driver', _engine?.driver ?? 'Unavailable'),
            _value('Engine device', _engine?.device ?? 'Unavailable'),
            _value('PCM format', _engine?.formatLabel ?? 'Unavailable'),
          ]),
          const SizedBox(height: 12),
          Text(
            'The engine format is measured before Android’s audio HAL. AAudio is an optional Android output driver; low-latency or exclusive access is device-dependent. Android’s mixer preference applies to the AudioTrack path. PocketLink cannot verify the final DAC hardware format. Native Direct USB output is not available yet.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
