import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/settings/app_settings.dart';
import '../../core/navigation/pocketlink_navigation.dart';
import '../../core/widgets/pocketlink_app_bar.dart';
import '../media/audio_output_status.dart';
import '../media/persistent_audio_player.dart';

class AudioOutputSettingsScreen extends StatefulWidget {
  const AudioOutputSettingsScreen({super.key});

  @override
  State<AudioOutputSettingsScreen> createState() => _AudioOutputSettingsScreenState();
}

class _AudioOutputSettingsScreenState extends State<AudioOutputSettingsScreen> {
  static const _pages = <String>['Overview', 'Output', 'Device', 'Engine', 'DSP', 'Diagnostics'];

  AudioOutputStatus? _status;
  AudioEngineOutputStatus? _engine;
  bool _loading = true;
  bool _requesting = false;
  bool _changingDriver = false;
  bool _changingDsp = false;
  List<double> _eqBandsDraft = List<double>.of(AppSettings.instance.pacDspEqBands);
  double _crossfeedMixDraft = AppSettings.instance.pacDspCrossfeedMix;
  double _stereoWidthDraft = AppSettings.instance.pacDspStereoWidth;
  double _bassDbDraft = AppSettings.instance.pacDspBassDb;
  double _trebleDbDraft = AppSettings.instance.pacDspTrebleDb;
  bool _compressorEnabledDraft = AppSettings.instance.pacDspCompressorEnabled;
  double _compressorThresholdDraft = AppSettings.instance.pacDspCompressorThresholdDb;
  double _compressorRatioDraft = AppSettings.instance.pacDspCompressorRatio;
  double _compressorKneeDraft = AppSettings.instance.pacDspCompressorKneeDb;
  double _compressorAttackDraft = AppSettings.instance.pacDspCompressorAttackMs;
  double _compressorReleaseDraft = AppSettings.instance.pacDspCompressorReleaseMs;
  bool _limiterEnabledDraft = AppSettings.instance.pacDspLimiterEnabled;
  double _songRate = 1.0;
  bool _changingSongRate = false;
  String? _message;
  String _page = 'Overview';
  StreamSubscription<AudioOutputStatus>? _audioOutputSubscription;

  @override
  void initState() {
    super.initState();
    PocketLinkNavigation.miniPlayerSuppressed.value = true;
    _songRate = AppSettings.instance.audioPlaybackRate;
    PersistentAudioPlayer.instance.addListener(_onPlayerChanged);
    _audioOutputSubscription = AudioOutputStatus.changes.listen((status) {
      if (!mounted) return;
      setState(() {
        _status = status;
        _message = null;
      });
    });
    unawaited(_refresh());
  }

  void _onPlayerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    if (mounted) setState(() => _loading = true);
    try {
      final results = await Future.wait<Object?>([
        AudioOutputStatus.refresh(),
        AudioEngineOutputStatus.readFromMpvPlayer(
          PersistentAudioPlayer.instance.player,
        ),
      ]);
      if (!mounted) return;
      setState(() {
        _status = results[0] as AudioOutputStatus?;
        _engine = results[1] as AudioEngineOutputStatus;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = 'Audio status could not be refreshed. ${error.toString()}';
      });
    }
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

  Future<void> _applySongRate(double value) async {
    if (_changingSongRate) return;
    final rate = value.clamp(0.5, 2.0).toDouble();
    setState(() {
      _songRate = rate;
      _changingSongRate = true;
      _message = null;
    });
    try {
      await PersistentAudioPlayer.instance.setAudioPlaybackRate(rate);
      if (!mounted) return;
      setState(() {
        _changingSongRate = false;
        _songRate = rate;
        _message = 'Playback rate saved at ${rate.toStringAsFixed(2)}×. Pitch changes with playback speed.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _changingSongRate = false;
        _songRate = AppSettings.instance.audioPlaybackRate;
        _message = 'The playback engine rejected the rate change: ${error.toString()}';
      });
    }
  }

  Future<void> _requestProfile(AudioOutputFormat profile) async {
    final status = _status;
    final deviceId = status?.expectedDeviceId;
    final encoding = profile.encoding;
    if (status == null || deviceId == null || encoding == null ||
        profile.channelCount == null) {
      setState(() => _message =
          'Android did not provide enough information to request this profile.');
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
          ? 'Android accepted the mixer preference. The final DAC signal is not verified.'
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
    final result =
        await AudioOutputStatus.clearBitPerfectPreference(deviceId: deviceId);
    if (!mounted) return;
    setState(() {
      _requesting = false;
      _message = result.success
          ? 'Android mixer preference cleared.'
          : result.reason;
    });
    await _refresh();
  }

  String _pacFormatLabel(PersistentAudioPlayer player) {
    if (!player.isPacActive) return 'Inactive';
    if (player.isPacDopActive) {
      return 'DoP carrier · ${player.pacSampleRateHz} Hz · ${player.pacChannelCount} ch';
    }
    final encoding = switch (player.pacEncodingCode) {
      2 => '16-bit PCM',
      3 => '24-bit packed PCM',
      4 => '32-bit PCM',
      _ => 'Unknown PCM',
    };
    return '$encoding · ${player.pacSampleRateHz} Hz · ${player.pacChannelCount} ch';
  }

  String _format(AudioOutputFormat format) {
    final rate = format.sampleRateHz % 1000 == 0
        ? '${format.sampleRateHz ~/ 1000} kHz'
        : '${(format.sampleRateHz / 1000).toStringAsFixed(1)} kHz';
    return '${format.encoding ?? '${format.bitDepth}-bit PCM'}  ·  $rate  ·  ${format.channelCount ?? '—'} ch';
  }

  String _usbIdLabel(AudioOutputStatus status) {
    final vendor =
        status.usbVendorId?.toRadixString(16).padLeft(4, '0').toUpperCase();
    final product =
        status.usbProductId?.toRadixString(16).padLeft(4, '0').toUpperCase();
    return '$vendor:$product';
  }

  String get _driver =>
      defaultTargetPlatform == TargetPlatform.android
          ? AppSettings.instance.audioOutputDriver
          : 'system';

  bool get _isUsbRoute => _status?.expectedIsUsbDac == true;
  bool get _hasUsbCandidate => _status?.usbDacAvailable == true;

  @override
  void dispose() {
    PersistentAudioPlayer.instance.removeListener(_onPlayerChanged);
    PocketLinkNavigation.miniPlayerSuppressed.value = false;
    unawaited(_audioOutputSubscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final deviceTitle = status?.expectedDeviceName ??
        (status?.usbDacAvailable == true
            ? status?.usbDacCandidateName ?? 'USB DAC detected'
            : 'No external DAC detected');
    final routeLabel = status?.expectedRoute ??
        (status?.usbDacAvailable == true
            ? 'USB device detected · active route not confirmed'
            : 'Android media route unavailable');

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
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          _heroCard(
            context,
            title: deviceTitle,
            subtitle: routeLabel,
            connected: status?.connected == true || _hasUsbCandidate,
            usbRoute: _isUsbRoute,
          ),
          const SizedBox(height: 16),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final page in _pages) ...[
                  ChoiceChip(
                    label: Text(page),
                    selected: _page == page,
                    onSelected: (_) => setState(() => _page = page),
                    showCheckmark: false,
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (_loading && status == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 36),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            switch (_page) {
              'Output' => _outputPage(context, status, isAndroid),
              'Device' => _devicePage(context, status),
              'Engine' => _enginePage(context),
              'DSP' => _dspPage(context),
              'Diagnostics' => _diagnosticsPage(context, status),
              _ => _overviewPage(context, status, routeLabel, deviceTitle),
            },
          if (_message != null) ...[
            const SizedBox(height: 14),
            _messageCard(context, _message!),
          ],
          if (_loading && status != null) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
        ],
      ),
    );
  }

  Widget _heroCard(
    BuildContext context, {
    required String title,
    required String subtitle,
    required bool connected,
    required bool usbRoute,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  usbRoute ? Icons.usb_rounded : Icons.graphic_eq_rounded,
                  color: colors.onPrimaryContainer,
                ),
              ),
              const Spacer(),
              _statusPill(
                context,
                connected ? 'CONNECTED' : 'BUILT-IN OUTPUT',
                connected,
              ),
            ],
          ),
          const SizedBox(height: 18),
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                ),
          ),
          const SizedBox(height: 5),
          Text(
            subtitle,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _infoPill(context, usbRoute ? 'USB DAC route' : 'System route'),
              _infoPill(context, 'Android ${_status?.androidApi ?? '—'}'),
              _infoPill(context, _driver == 'aaudio' ? 'AAudio' : 'AudioTrack'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _overviewPage(
    BuildContext context,
    AudioOutputStatus? status,
    String routeLabel,
    String deviceTitle,
  ) {
    final engine = _engine;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(context, 'At a glance', 'The active Android route and player output.'),
        _groupCard(context, [
          _detailRow(context, 'Output device', deviceTitle, icon: Icons.speaker_group_outlined),
          _detailRow(context, 'Media route', routeLabel, icon: Icons.route_outlined),
          _detailRow(
            context,
            'Configured driver',
            _driver == 'aaudio' ? 'AAudio' : 'Android AudioTrack',
            icon: Icons.graphic_eq_rounded,
          ),
          _detailRow(
            context,
            'Active renderer',
            PersistentAudioPlayer.instance.isPacActive
                ? 'PocketLink Audio Core'
                : _engine?.driver ?? '—',
            icon: Icons.multitrack_audio_rounded,
          ),
          _detailRow(
            context,
            'Engine format',
            PersistentAudioPlayer.instance.isPacActive
                ? _pacFormatLabel(PersistentAudioPlayer.instance)
                : engine?.formatLabel ?? '—',
            icon: Icons.equalizer_rounded,
          ),
          _detailRow(
            context,
            'Android mixer rate',
            status?.systemMixerRateHz == null
                ? 'Not reported'
                : '${(status!.systemMixerRateHz! / 1000).toStringAsFixed(1)} kHz',
            icon: Icons.tune_rounded,
          ),
        ]),
        const SizedBox(height: 18),
        _sectionTitle(context, 'Quick setup', 'Common controls, without the advanced detail.'),
        _groupCard(context, [
          ListTile(
            leading: const Icon(Icons.settings_input_component_rounded),
            title: const Text('Configure output'),
            subtitle: const Text('Choose the Android audio driver and mixer profile'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => setState(() => _page = 'Output'),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.usb_rounded),
            title: const Text('DAC information'),
            subtitle: const Text('USB identity, supported rates and formats'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => setState(() => _page = 'Device'),
          ),
        ]),
        const SizedBox(height: 18),
        _notice(
          context,
          icon: Icons.info_outline_rounded,
          title: 'Output accuracy',
          body: 'Android-reported capabilities and the player PCM format do not prove the final format received by the DAC.',
        ),
      ],
    );
  }

  Widget _outputPage(
    BuildContext context,
    AudioOutputStatus? status,
    bool isAndroid,
  ) {
    final profiles = status?.bitPerfectProfiles ?? const <AudioOutputFormat>[];
    final expectedUsb = status?.expectedIsUsbDac == true;
    final preferred = status?.isBitPerfectPreferenceSet == true;
    final api = status?.androidApi;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(context, 'Output mode', 'Select the playback path used by the current MPV engine.'),
        _groupCard(context, [
          RadioListTile<String>(
            value: 'system',
            groupValue: _driver,
            onChanged: _changingDriver ? null : (value) {
              if (value != null) unawaited(_selectDriver(value));
            },
            title: const Text('System output'),
            subtitle: const Text('AudioTrack · Android-managed routing'),
          ),
          if (isAndroid)
            RadioListTile<String>(
              value: 'aaudio',
              groupValue: _driver,
              onChanged: _changingDriver || (api != null && api < 26)
                  ? null
                  : (value) {
                      if (value != null) unawaited(_selectDriver(value));
                    },
              title: const Text('AAudio'),
              subtitle: const Text('Low-latency native output · device support varies'),
            ),
          if (_changingDriver)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: LinearProgressIndicator(),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: OutlinedButton.icon(
              onPressed: _changingDriver ? null : () => unawaited(_selectDriver('system')),
              icon: const Icon(Icons.restart_alt_rounded),
              label: const Text('Restore system output'),
            ),
          ),
        ]),
        const SizedBox(height: 18),
        _sectionTitle(context, 'Android bit-perfect mixer', 'A system mixer preference for a selected USB DAC.'),
        _groupCard(context, [
          ListTile(
            leading: Icon(
              preferred ? Icons.verified_outlined : Icons.tune_rounded,
              color: preferred ? Theme.of(context).colorScheme.primary : null,
            ),
            title: Text(preferred ? 'Mixer preference requested' : 'No mixer preference'),
            subtitle: Text(status?.bitPerfectProfileLabel ??
                'Android audio capability information unavailable'),
          ),
          if (profiles.isNotEmpty) ...[
            const Divider(height: 1),
            for (final profile in profiles)
              ListTile(
                title: Text(_format(profile)),
                subtitle: const Text('Profile advertised by Android'),
                trailing: _requesting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.chevron_right_rounded),
                onTap: _requesting ||
                        _changingDriver ||
                        _driver == 'aaudio' ||
                        !expectedUsb ||
                        profile.encoding == null ||
                        profile.channelCount == null
                    ? null
                    : () => unawaited(_requestProfile(profile)),
              ),
          ] else
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Text(
                status?.bitPerfectProfiles == null
                    ? 'Android 14 or later is required for preferred mixer profiles.'
                    : 'No bit-perfect mixer profile was advertised for the selected output.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (_driver == 'aaudio')
            const ListTile(
              title: Text('Switch to System output to configure this'),
              subtitle: Text('Android mixer preferences apply to the AudioTrack path, not AAudio.'),
            ),
          if (preferred)
            ListTile(
              leading: const Icon(Icons.clear_rounded),
              title: const Text('Clear mixer preference'),
              onTap: _requesting ? null : () => unawaited(_clearPreference()),
            ),
        ]),
        const SizedBox(height: 14),
        _sectionTitle(context, 'Song Rate', 'Adjust playback speed independently of output sample rate.'),
        _groupCard(context, [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Playback speed',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text(
                      '${_songRate.toStringAsFixed(2)}×',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ],
                ),
                Slider(
                  value: _songRate,
                  min: 0.5,
                  max: 2.0,
                  divisions: 30,
                  label: '${_songRate.toStringAsFixed(2)}×',
                  onChanged: _changingSongRate
                      ? null
                      : (value) => setState(() => _songRate = value),
                  onChangeEnd: _applySongRate,
                ),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Pitch changes with speed · saved across sessions',
                      ),
                    ),
                    TextButton(
                      onPressed: _changingSongRate
                          ? null
                          : () => unawaited(_applySongRate(1.0)),
                      child: const Text('Reset'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ]),
        const SizedBox(height: 14),
        _groupCard(context, [
          ExpansionTile(
            key: const PageStorageKey<String>('audio-output-more-modes'),
            leading: const Icon(Icons.tune_rounded),
            title: const Text('More output modes'),
            subtitle: const Text('Advanced transports requiring PAC native output'),
            children: const [
              ListTile(
                title: Text('Exclusive USB'),
                subtitle: Text('Requires PAC-owned USB Audio Class streaming and exclusive interface control.'),
                trailing: Text('Unavailable'),
                enabled: false,
              ),
              ListTile(
                title: Text('Exclusive built-in DAC'),
                subtitle: Text('Requires a PAC-owned wired-output path outside Android AudioTrack routing.'),
                trailing: Text('Unavailable'),
                enabled: false,
              ),
              ListTile(
                title: Text('Direct USB'),
                subtitle: Text('Requires native USB Audio Class streaming, permission handling and endpoint negotiation.'),
                trailing: Text('Unavailable'),
                enabled: false,
              ),
            ],
          ),
        ]),
        _notice(
          context,
          icon: Icons.warning_amber_rounded,
          title: 'Not a bit-perfect guarantee',
          body: 'Android accepting a preferred mixer profile does not confirm that the player opened it or that the DAC receives unchanged samples.',
        ),
      ],
    );
  }

  Widget _devicePage(BuildContext context, AudioOutputStatus? status) {
    final usbAvailable = status?.usbDacAvailable == true;
    final formats = <String>[
      if (status != null && status.sampleRatesHz.isNotEmpty)
        'Sample rates  ·  ${status.sampleRateLabel}',
      if (status != null && status.bitDepths.isNotEmpty)
        'Bit depth  ·  ${status.bitDepthLabel}',
      if (status != null && status.encodings.isNotEmpty)
        'PCM encoding  ·  ${status.encodingLabel}',
      if (status != null && status.channelCounts.isNotEmpty)
        'Channels  ·  ${status.channelCountLabel}',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(context, 'Connected hardware', 'Identity and capabilities reported by Android.'),
        _groupCard(context, [
          ListTile(
            leading: Icon(usbAvailable ? Icons.usb_rounded : Icons.headphones_rounded),
            title: Text(usbAvailable
                ? status?.usbDacCandidateName ?? 'USB audio device'
                : status?.expectedDeviceName ?? 'No USB DAC detected'),
            subtitle: Text(usbAvailable
                ? 'USB audio device enumerated'
                : status?.expectedRoute ?? 'Connect a USB DAC to inspect its capabilities'),
            trailing: Icon(
              usbAvailable ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded,
            ),
          ),
          if (usbAvailable) ...[
            const Divider(height: 1),
            if (status?.usbManufacturer != null)
              _detailRow(context, 'Manufacturer', status!.usbManufacturer!),
            if (status?.usbVendorId != null && status?.usbProductId != null)
              _detailRow(context, 'USB ID', _usbIdLabel(status!)),
            if (status?.usbUacVersion != null)
              _detailRow(context, 'USB Audio Class', 'UAC ${status!.usbUacVersion}'),
            if (status?.usbAudioInterfaceCount != null)
              _detailRow(context, 'Audio interfaces', '${status!.usbAudioInterfaceCount}'),
            if (status?.usbStreamingInterfaceCount != null)
              _detailRow(context, 'Streaming interfaces', '${status!.usbStreamingInterfaceCount}'),
            if (status?.usbStreamingEndpointCount != null)
              _detailRow(context, 'Streaming endpoints', '${status!.usbStreamingEndpointCount}'),
            if (status?.usbMaxPowerMa != null)
              _detailRow(context, 'Declared USB power', '${status!.usbMaxPowerMa} mA'),
          ],
        ]),
        const SizedBox(height: 18),
        _sectionTitle(context, 'Supported formats', 'Output-device capabilities, not the current stream format.'),
        _groupCard(context, [
          if (formats.isEmpty)
            const ListTile(
              title: Text('Format information unavailable'),
              subtitle: Text('Android did not report supported formats for this route.'),
            )
          else
            for (final format in formats)
              _detailRow(
                context,
                format.split('  ·  ').first,
                format.split('  ·  ').skip(1).join('  ·  '),
              ),
        ]),
        const SizedBox(height: 14),
        _notice(
          context,
          icon: Icons.usb_off_rounded,
          title: 'USB access',
          body: 'Detection reads Android USB and audio descriptors. PocketLink does not yet claim exclusive ownership of the USB interface or direct USB streaming.',
        ),
      ],
    );
  }

  Widget _diagnosticsPage(
    BuildContext context,
    AudioOutputStatus? status,
  ) {
    final engine = _engine;
    final player = PersistentAudioPlayer.instance;
    final pacActive = player.isPacActive;
    final profiles = status?.bitPerfectProfiles;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(
          context,
          'Audio diagnostics',
          'A compact snapshot of the route and output pipeline.',
        ),
        _groupCard(context, [
          _detailRow(context, 'Android API', status?.androidApi?.toString() ?? 'Unavailable'),
          _detailRow(context, 'Selected route', status?.expectedRoute ?? 'Unknown'),
          _detailRow(context, 'Selected device ID', status?.expectedDeviceId?.toString() ?? 'Unknown'),
          _detailRow(context, 'USB device enumerated', _hasUsbCandidate ? 'Yes' : 'No'),
          _detailRow(context, 'USB DAC is active route', _isUsbRoute ? 'Yes' : 'No'),
          _detailRow(context, 'Mixer sample rate', status?.systemMixerRateHz == null
              ? 'Unavailable'
              : '${status!.systemMixerRateHz} Hz'),
          _detailRow(context, 'Mixer profiles', profiles == null
              ? 'API unavailable'
              : '${profiles.length} reported'),
          _detailRow(context, 'Mixer preference', status?.isBitPerfectPreferenceSet == true
              ? 'Requested'
              : 'Not requested'),
        ]),
        const SizedBox(height: 14),
        _groupCard(context, [
          _detailRow(
            context,
            'Playback engine',
            pacActive ? 'PocketLink Audio Core (PAC)' : 'MPV',
          ),
          _detailRow(
            context,
            'Output driver',
            pacActive ? 'Android AudioTrack · PAC' : engine?.driver ?? 'Unavailable',
          ),
          _detailRow(context, 'Output device', engine?.device ?? 'Android managed route'),
          _detailRow(
            context,
            pacActive ? 'PAC stream format' : 'Engine PCM',
            pacActive ? _pacFormatLabel(player) : engine?.formatLabel ?? 'Unavailable',
          ),
          if (pacActive)
            _detailRow(context, 'MPV role', 'Queue and timeline coordinator · fallback'),
        ]),
        const SizedBox(height: 14),
        OutlinedButton.icon(
          onPressed: _loading ? null : () => unawaited(_refresh()),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Refresh diagnostics'),
        ),
        const SizedBox(height: 10),
        _notice(
          context,
          icon: Icons.info_outline_rounded,
          title: 'Diagnostic boundary',
          body: 'This snapshot reports Android capabilities and the active PocketLink playback path. It cannot read the final USB DAC hardware signal or certify bit-perfect playback.',
        ),
      ],
    );
  }

  Widget _enginePage(BuildContext context) {
    final engine = _engine;
    final player = PersistentAudioPlayer.instance;
    final pacActive = player.isPacActive;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(
          context,
          'Playback engine',
          pacActive
              ? 'PAC is rendering the current local Android queue.'
              : 'MPV is active; PAC starts automatically for eligible local Android queues.',
        ),
        _groupCard(context, [
          _detailRow(
            context,
            'Active engine',
            pacActive ? 'PocketLink Audio Core (PAC)' : 'MPV',
            icon: Icons.play_circle_outline_rounded,
          ),
          _detailRow(
            context,
            'Output driver',
            pacActive ? 'Android AudioTrack · PAC' : engine?.driver ?? 'Unavailable',
          ),
          _detailRow(context, 'Output device', engine?.device ?? 'Android managed route'),
          _detailRow(
            context,
            pacActive ? 'PAC stream format' : 'PCM format',
            pacActive ? _pacFormatLabel(player) : engine?.formatLabel ?? 'Unavailable',
          ),
        ]),
        const SizedBox(height: 18),
        _sectionTitle(context, 'PocketLink Audio Core', 'PAC · native playback engine'),
        _groupCard(context, [
          ListTile(
            leading: const Icon(Icons.memory_rounded),
            title: const Text('PAC Engine'),
            subtitle: Text(
              pacActive
                  ? 'Native decoder → Android AudioTrack. MPV remains the queue/timeline coordinator and fallback.'
                  : 'PAC is connected to eligible local Android queues. MPV remains active for unsupported sources and output modes.',
            ),
            trailing: _statusPill(
              context,
              pacActive ? 'ACTIVE' : 'STANDBY',
              pacActive,
            ),
          ),
          const Divider(height: 1),
          _detailRow(context, 'Fallback engine', 'MPV'),
          _detailRow(
            context,
            'PCM handling',
            pacActive
                ? _pacFormatLabel(player)
                : 'Native PCM decoder and AudioTrack path · waiting for an eligible local queue',
          ),
        ]),
        const SizedBox(height: 14),
        _notice(
          context,
          icon: Icons.swap_horiz_rounded,
          title: 'Automatic fallback',
          body: 'PAC is selected only for eligible local Android queues. Unsupported codecs, output failures, AAudio selection and non-local sources continue through MPV.',
        ),
      ],
    );
  }

  Future<void> _applyDspPreset(int? preset) async {
    if (preset == null) return;
    if (preset == 4) {
      await _applyDspEqBands(
        AppSettings.instance.pacDspEqBands,
        crossfeedMix: AppSettings.instance.pacDspCrossfeedMix,
        stereoWidth: AppSettings.instance.pacDspStereoWidth,
      );
      return;
    }
    setState(() {
      _changingDsp = true;
      _message = null;
    });
    try {
      await PersistentAudioPlayer.instance.setPacDspPreset(preset);
      if (!mounted) return;
      final dopActive = PersistentAudioPlayer.instance.isPacDopActive;
      setState(() {
        _changingDsp = false;
        _message = preset == 0
            ? 'DSP disabled. PAC uses its byte-exact RAW path when no format conversion is required.'
            : dopActive
                ? 'Preset saved. DSP will apply to the next PCM session; DoP carrier playback remains unprocessed.'
                : 'DSP preset saved and applied to the active PAC PCM session, if one is playing.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _changingDsp = false;
        _message = 'PAC could not apply the DSP preset: ${error.toString()}';
      });
    }
  }

  Future<void> _resetDsp() async {
    await _applyDspEqBands(
      List<double>.filled(10, 0.0),
      crossfeedMix: 0.0,
      stereoWidth: 1.0,
      bassDb: 0.0,
      trebleDb: 0.0,
      compressorEnabled: false,
      compressorThresholdDb: -12.0,
      compressorRatio: 3.0,
      compressorKneeDb: 6.0,
      compressorAttackMs: 8.0,
      compressorReleaseMs: 120.0,
      limiterEnabled: false,
    );
    if (!mounted) return;
    await _applyDspPreset(0);
  }

  Future<void> _applyDspEqBands(
    List<double> gainsDb, {
    double? crossfeedMix,
    double? stereoWidth,
    double? bassDb,
    double? trebleDb,
    bool? compressorEnabled,
    double? compressorThresholdDb,
    double? compressorRatio,
    double? compressorKneeDb,
    double? compressorAttackMs,
    double? compressorReleaseMs,
    bool? limiterEnabled,
  }) async {
    if (_changingDsp) return;
    final mix = crossfeedMix ?? _crossfeedMixDraft;
    final width = stereoWidth ?? _stereoWidthDraft;
    final bass = bassDb ?? _bassDbDraft;
    final treble = trebleDb ?? _trebleDbDraft;
    final compressor = compressorEnabled ?? _compressorEnabledDraft;
    final threshold = compressorThresholdDb ?? _compressorThresholdDraft;
    final ratio = compressorRatio ?? _compressorRatioDraft;
    final knee = compressorKneeDb ?? _compressorKneeDraft;
    final attack = compressorAttackMs ?? _compressorAttackDraft;
    final release = compressorReleaseMs ?? _compressorReleaseDraft;
    final limiter = limiterEnabled ?? _limiterEnabledDraft;
    setState(() {
      _changingDsp = true;
      _eqBandsDraft = List<double>.of(gainsDb);
      _crossfeedMixDraft = mix;
      _stereoWidthDraft = width;
      _bassDbDraft = bass;
      _trebleDbDraft = treble;
      _compressorEnabledDraft = compressor;
      _compressorThresholdDraft = threshold;
      _compressorRatioDraft = ratio;
      _compressorKneeDraft = knee;
      _compressorAttackDraft = attack;
      _compressorReleaseDraft = release;
      _limiterEnabledDraft = limiter;
      _message = null;
    });
    try {
      await PersistentAudioPlayer.instance.setPacDspEqBands(
        gainsDb,
        crossfeedMix: mix,
        stereoWidth: width,
        bassDb: bass,
        trebleDb: treble,
        compressorEnabled: compressor,
        compressorThresholdDb: threshold,
        compressorRatio: ratio,
        compressorKneeDb: knee,
        compressorAttackMs: attack,
        compressorReleaseMs: release,
        limiterEnabled: limiter,
      );
      if (!mounted) return;
      setState(() {
        _changingDsp = false;
        _message = PersistentAudioPlayer.instance.isPacDopActive
            ? 'Custom DSP saved. DoP carrier playback remains unprocessed.'
            : PersistentAudioPlayer.instance.isPacActive
                ? 'Custom DSP saved and applied to PAC PCM playback.'
                : 'Custom DSP saved. It will apply to the next eligible PAC PCM session.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _changingDsp = false;
        _eqBandsDraft = List<double>.of(AppSettings.instance.pacDspEqBands);
        _crossfeedMixDraft = AppSettings.instance.pacDspCrossfeedMix;
        _stereoWidthDraft = AppSettings.instance.pacDspStereoWidth;
        _bassDbDraft = AppSettings.instance.pacDspBassDb;
        _trebleDbDraft = AppSettings.instance.pacDspTrebleDb;
        _compressorEnabledDraft = AppSettings.instance.pacDspCompressorEnabled;
        _compressorThresholdDraft = AppSettings.instance.pacDspCompressorThresholdDb;
        _compressorRatioDraft = AppSettings.instance.pacDspCompressorRatio;
        _compressorKneeDraft = AppSettings.instance.pacDspCompressorKneeDb;
        _compressorAttackDraft = AppSettings.instance.pacDspCompressorAttackMs;
        _compressorReleaseDraft = AppSettings.instance.pacDspCompressorReleaseMs;
        _limiterEnabledDraft = AppSettings.instance.pacDspLimiterEnabled;
        _message = 'PAC could not apply custom DSP settings: ${error.toString()}';
      });
    }
  }

  Widget _dspSliderRow(
    BuildContext context,
    String label,
    double value,
    double min,
    double max,
    String suffix,
    ValueChanged<double> onChanged,
    ValueChanged<double> onChangeEnd,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(child: Text(label)),
            Text('${value.toStringAsFixed(1)}$suffix'),
          ]),
          Slider(
            min: min,
            max: max,
            value: value.clamp(min, max).toDouble(),
            onChanged: _changingDsp ? null : onChanged,
            onChangeEnd: _changingDsp ? null : onChangeEnd,
          ),
        ],
      ),
    );
  }

  Widget _dspPage(BuildContext context) {
    final settings = AppSettings.instance;
    final preset = settings.pacDspCustomEqEnabled ? 4 : settings.pacDspPreset;
    final player = PersistentAudioPlayer.instance;
    final presets = <(int, String, String)>[
      (
        0,
        'Off',
        'No sample processing. Preserves source PCM bytes when the negotiated path allows it.',
      ),
      (
        1,
        'Bass',
        'Subtle low-frequency emphasis with a restrained high-frequency lift.',
      ),
      (2, 'Vocal', 'A mild presence-range emphasis for speech and vocals.'),
      (3, 'Warm', 'A gentle midrange tilt with softer high-frequency energy.'),
    ];
    final selected = preset == 4
        ? (4, 'Custom DSP', 'Your saved EQ, spatial and dynamics settings.')
        : presets.firstWhere((item) => item.$1 == preset);
    final activePlayback = !player.isPacActive
        ? 'No active PAC session'
        : player.isPacDopActive
            ? 'DoP carrier · DSP bypassed'
            : 'PAC PCM session';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(
          context,
          'PAC DSP Studio',
          'Native processing · applied after decoding and resampling',
        ),
        _groupCard(context, [
          ListTile(
            leading: const Icon(Icons.graphic_eq_rounded),
            title: const Text('DSP profile'),
            subtitle: Text(selected.$3),
            trailing: DropdownButton<int>(
              value: preset,
              onChanged: _changingDsp ? null : _applyDspPreset,
              items: [
                for (final item in [
                  ...presets,
                  (4, 'Custom DSP', 'Custom equalizer, spatial and dynamics processing'),
                ])
                  DropdownMenuItem<int>(
                    value: item.$1,
                    child: Text(item.$2),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          _detailRow(
            context,
            'Processing engine',
            'Rust · native PAC PCM pipeline',
          ),
          _detailRow(context, 'Active playback', activePlayback),
          _detailRow(context, 'Default profile', 'Off'),
        ]),
        const SizedBox(height: 12),
        _groupCard(context, [
          SwitchListTile(
            title: const Text('ReplayGain'),
            subtitle: const Text(
              'Normalize tagged tracks. Track gain takes priority; album gain is the fallback. Positive gain uses sample-peak soft control; DoP is always bypassed.',
            ),
            value: settings.pacReplayGainEnabled,
            onChanged: _changingDsp
                ? null
                : (enabled) async {
                    try {
                      await player.setPacReplayGainEnabled(enabled);
                      if (!mounted) return;
                      setState(() {
                        _message = enabled
                            ? 'ReplayGain enabled for tagged PAC PCM tracks.'
                            : 'ReplayGain disabled.';
                      });
                    } catch (error) {
                      if (!mounted) return;
                      setState(() {
                        _message = 'PAC ReplayGain could not be changed: $error';
                      });
                    }
                  },
          ),
        ]),
        const SizedBox(height: 12),
        _groupCard(context, [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    '10-band equalizer',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton.icon(
                  onPressed: _changingDsp
                      ? null
                      : _resetDsp,
                  icon: const Icon(Icons.restart_alt_rounded, size: 18),
                  label: const Text('Reset'),
                ),
              ],
            ),
          ),
          for (var index = 0; index < 10; index++)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
              child: Row(
                children: [
                  SizedBox(
                    width: 54,
                    child: Text(
                      const [
                        '31', '62', '125', '250', '500',
                        '1k', '2k', '4k', '8k', '16k',
                      ][index],
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      min: -12,
                      max: 12,
                      divisions: 48,
                      value: _eqBandsDraft[index].clamp(-12.0, 12.0).toDouble(),
                      onChanged: _changingDsp
                          ? null
                          : (value) => setState(() {
                                _eqBandsDraft[index] = value;
                              }),
                      onChangeEnd: _changingDsp
                          ? null
                          : (_) => _applyDspEqBands(_eqBandsDraft),
                    ),
                  ),
                  SizedBox(
                    width: 48,
                    child: Text(
                      '${_eqBandsDraft[index] >= 0 ? '+' : ''}${_eqBandsDraft[index].toStringAsFixed(1)}',
                      textAlign: TextAlign.end,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
            child: Text(
              '31 Hz – 16 kHz · ±12 dB per band · 18 dB combined EQ/spatial headroom budget. Changes apply on release.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              children: [
                const Expanded(child: Text('Headphone crossfeed')),
                Text('${(_crossfeedMixDraft * 100).round()}%'),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Slider(
              min: 0,
              max: 1,
              divisions: 20,
              value: _crossfeedMixDraft,
              onChanged: _changingDsp
                  ? null
                  : (value) => setState(() => _crossfeedMixDraft = value),
              onChangeEnd: _changingDsp
                  ? null
                  : (_) => _applyDspEqBands(
                        _eqBandsDraft,
                        crossfeedMix: _crossfeedMixDraft,
                        stereoWidth: _stereoWidthDraft,
                      ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Row(
              children: [
                const Expanded(child: Text('Stereo width')),
                Text('${(_stereoWidthDraft * 100).round()}%'),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Slider(
              min: 0,
              max: 1.6,
              divisions: 32,
              value: _stereoWidthDraft,
              onChanged: _changingDsp
                  ? null
                  : (value) => setState(() => _stereoWidthDraft = value),
              onChangeEnd: _changingDsp
                  ? null
                  : (_) => _applyDspEqBands(
                        _eqBandsDraft,
                        crossfeedMix: _crossfeedMixDraft,
                        stereoWidth: _stereoWidthDraft,
                      ),
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              'Tone shelves',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          _dspSliderRow(
            context, 'Bass shelf', _bassDbDraft, -12, 12, ' dB',
            (v) => setState(() => _bassDbDraft = v),
            (_) => _applyDspEqBands(_eqBandsDraft, bassDb: _bassDbDraft),
          ),
          _dspSliderRow(
            context, 'Treble shelf', _trebleDbDraft, -12, 12, ' dB',
            (v) => setState(() => _trebleDbDraft = v),
            (_) => _applyDspEqBands(_eqBandsDraft, trebleDb: _trebleDbDraft),
          ),
          const Divider(height: 1),
          SwitchListTile(
            title: const Text('Compressor'),
            subtitle: const Text('Soft-knee dynamic-range control'),
            value: _compressorEnabledDraft,
            onChanged: _changingDsp ? null : (v) {
              setState(() => _compressorEnabledDraft = v);
              _applyDspEqBands(_eqBandsDraft, compressorEnabled: v);
            },
          ),
          _dspSliderRow(
            context, 'Threshold', _compressorThresholdDraft, -60, 0, ' dB',
            (v) => setState(() => _compressorThresholdDraft = v),
            (_) => _applyDspEqBands(
              _eqBandsDraft,
              compressorThresholdDb: _compressorThresholdDraft,
            ),
          ),
          _dspSliderRow(
            context, 'Ratio', _compressorRatioDraft, 1, 20, ':1',
            (v) => setState(() => _compressorRatioDraft = v),
            (_) => _applyDspEqBands(
              _eqBandsDraft,
              compressorRatio: _compressorRatioDraft,
            ),
          ),
          _dspSliderRow(
            context, 'Knee', _compressorKneeDraft, 0, 24, ' dB',
            (v) => setState(() => _compressorKneeDraft = v),
            (_) => _applyDspEqBands(
              _eqBandsDraft,
              compressorKneeDb: _compressorKneeDraft,
            ),
          ),
          _dspSliderRow(
            context, 'Attack', _compressorAttackDraft, 1, 100, ' ms',
            (v) => setState(() => _compressorAttackDraft = v),
            (_) => _applyDspEqBands(
              _eqBandsDraft,
              compressorAttackMs: _compressorAttackDraft,
            ),
          ),
          _dspSliderRow(
            context, 'Release', _compressorReleaseDraft, 10, 1000, ' ms',
            (v) => setState(() => _compressorReleaseDraft = v),
            (_) => _applyDspEqBands(
              _eqBandsDraft,
              compressorReleaseMs: _compressorReleaseDraft,
            ),
          ),
          SwitchListTile(
            title: const Text('Soft peak control'),
            subtitle: const Text('Gentle saturation stage; not a true-peak limiter'),
            value: _limiterEnabledDraft,
            onChanged: _changingDsp ? null : (v) {
              setState(() => _limiterEnabledDraft = v);
              _applyDspEqBands(_eqBandsDraft, limiterEnabled: v);
            },
          ),
        ]),
        const SizedBox(height: 14),
        _notice(
          context,
          icon: Icons.info_outline_rounded,
          title: 'Processing and bit-perfect output',
          body:
              'Any EQ, spatial, tone or dynamics processing changes sample values, so processed playback is not bit-perfect. Off keeps DSP out of the signal path. DoP carrier playback cannot use DSP and remains unchanged.',
        ),
        const SizedBox(height: 10),
        _notice(
          context,
          icon: Icons.tune_rounded,
          title: 'Current profile scope',
          body:
              'EQ, tone shelves, crossfeed, stereo width, compressor, soft peak control and opt-in ReplayGain are available. User-named presets and named BS2B crossfeed presets are not exposed yet.',
        ),
      ],
    );
  }

  Widget _sectionTitle(BuildContext context, String title, String subtitle) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            )),
            const SizedBox(height: 3),
            Text(subtitle, style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            )),
          ],
        ),
      );

  Widget _groupCard(BuildContext context, List<Widget> children) => Card(
        margin: EdgeInsets.zero,
        elevation: 0,
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(mainAxisSize: MainAxisSize.min, children: children),
      );

  Widget _detailRow(
    BuildContext context,
    String title,
    String value, {
    IconData? icon,
  }) =>
      ListTile(
        leading: icon == null ? null : Icon(icon, size: 20),
        title: Text(title, style: Theme.of(context).textTheme.bodyMedium),
        subtitle: Text(value),
        dense: true,
        visualDensity: VisualDensity.compact,
      );

  Widget _notice(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String body,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: colors.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                )),
                const SizedBox(height: 4),
                Text(body, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _messageCard(BuildContext context, String message) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(message),
      );

  Widget _statusPill(BuildContext context, String label, bool active) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: active ? colors.primaryContainer : colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(30),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
              color: active ? colors.onPrimaryContainer : colors.onSurfaceVariant,
            ),
      ),
    );
  }

  Widget _infoPill(BuildContext context, String label) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(30),
        ),
        child: Text(label, style: Theme.of(context).textTheme.labelSmall),
      );
}
