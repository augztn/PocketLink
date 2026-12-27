import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class LinuxHostingAgentConfig {
  const LinuxHostingAgentConfig({required this.endpoint, required this.token});
  final String endpoint;
  final String token;
}

class LinuxHostingAgentApi {
  LinuxHostingAgentApi({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const _endpointKey = 'pocketlink_linux_hosting_endpoint';
  static const _tokenKey = 'pocketlink_linux_hosting_token';
  final FlutterSecureStorage _storage;

  static bool isValidEndpoint(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null || !uri.hasAuthority || uri.userInfo.isNotEmpty ||
        uri.query.isNotEmpty || uri.fragment.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        !{'https', 'http'}.contains(uri.scheme.toLowerCase())) {
      return false;
    }
    if (uri.scheme.toLowerCase() == 'https') return uri.host.isNotEmpty;
    return const {'localhost', '127.0.0.1', '::1'}.contains(uri.host.toLowerCase());
  }

  Future<LinuxHostingAgentConfig?> loadConfig() async {
    final endpoint = await _storage.read(key: _endpointKey);
    final token = await _storage.read(key: _tokenKey);
    if (endpoint == null || token == null || !isValidEndpoint(endpoint) || token.length < 32) {
      return null;
    }
    return LinuxHostingAgentConfig(endpoint: endpoint, token: token);
  }

  Future<void> saveConfig({required String endpoint, required String token}) async {
    final normalized = endpoint.trim().replaceFirst(RegExp(r'/+$'), '');
    if (!isValidEndpoint(normalized)) {
      throw const FormatException('Use an HTTPS agent URL. HTTP is allowed only for localhost.');
    }
    if (token.trim().length < 32 || token.trim().contains(RegExp(r'\s'))) {
      throw const FormatException('The hosting API bearer token must be at least 32 characters with no spaces.');
    }
    await _storage.write(key: _endpointKey, value: normalized);
    await _storage.write(key: _tokenKey, value: token.trim());
  }

  Future<void> disconnect() async {
    await _storage.delete(key: _endpointKey);
    await _storage.delete(key: _tokenKey);
  }

  Dio _client(LinuxHostingAgentConfig config) => Dio(BaseOptions(
        baseUrl: '${config.endpoint}/',
        connectTimeout: const Duration(seconds: 10),
        sendTimeout: const Duration(seconds: 90),
        receiveTimeout: const Duration(seconds: 90),
        headers: {'Authorization': 'Bearer ${config.token}'},
        validateStatus: (status) => status != null && status >= 200 && status < 500,
      ));

  Future<Map<String, dynamic>> capabilities(LinuxHostingAgentConfig config) async {
    final response = await _client(config).get<Map<String, dynamic>>('api/capabilities');
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'Could not authenticate with the Linux Hosting Agent.',
      );
    }
    return response.data!;
  }

  Future<List<Map<String, dynamic>>> applications(LinuxHostingAgentConfig config) async {
    final response = await _client(config).get<Map<String, dynamic>>('api/apps');
    if (response.statusCode != 200) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'Could not list Linux-hosted applications.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> createApplication(
    LinuxHostingAgentConfig config, {
    required String name,
    required String slug,
    required String runtime,
    required String kind,
  }) async {
    final response = await _client(config).post<Map<String, dynamic>>('api/apps', data: {
      'name': name,
      'slug': slug,
      'runtime': runtime,
      'kind': kind,
    });
    if (response.statusCode != 200 || response.data?['app'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'Could not create application.',
      );
    }
    return Map<String, dynamic>.from(response.data!['app'] as Map);
  }

  Future<Map<String, dynamic>> deployArchive(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String archivePath,
    required bool isStatic,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final fileName = archivePath.split(RegExp(r'[/\\\\]')).last;
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(archivePath, filename: fileName),
    });
    final route = isStatic ? 'deploy' : 'deploy/source';
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/$appId/$route',
      data: form,
      options: Options(contentType: Headers.multipartFormDataContentType),
    );
    if (response.statusCode != 200 || response.data?['deployment'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'Deployment failed.',
      );
    }
    return Map<String, dynamic>.from(response.data!['deployment'] as Map);
  }

  Future<Map<String, dynamic>> lifecycle(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String action,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !const {'start', 'stop', 'restart', 'status'}.contains(action)) {
      throw const FormatException('Invalid application action.');
    }
    final response = action == 'status'
        ? await _client(config).get<Map<String, dynamic>>('api/apps/$appId/status')
        : await _client(config).post<Map<String, dynamic>>('api/apps/$appId/$action');
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'Application action failed.',
      );
    }
    return response.data!;
  }

  Future<String> logs(LinuxHostingAgentConfig config, String appId) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/logs',
      queryParameters: {'tail': 200},
    );
    if (response.statusCode != 200) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'Could not load workload logs.',
      );
    }
    return response.data?['logs'] as String? ?? '';
  }
}


extension LinuxHostingAgentWebhooks on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> configureWebhook(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String repositoryUrl,
    required String branch,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/$appId/webhook',
      data: {'repository_url': repositoryUrl.trim(), 'branch': branch.trim()},
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'Could not configure GitHub deployment.',
      );
    }
    return response.data!;
  }
}


extension LinuxHostingAgentSecrets on LinuxHostingAgentApi {
  Future<List<String>> secretNames(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/secrets',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'Could not list application secrets.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items
        .whereType<Map>()
        .map((item) => item['name'])
        .whereType<String>()
        .toList(growable: false);
  }

  Future<void> putSecret(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String name,
    required String value,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[A-Z_][A-Z0-9_]{0,127}$').hasMatch(name)) {
      throw const FormatException('Invalid application or secret name.');
    }
    if (value.isEmpty ||
        value.contains(RegExp(r'[\r\n\x00]')) ||
        utf8.encode(value).length > 16 * 1024) {
      throw const FormatException('Secret values must be non-empty, single-line and no larger than 16 KiB.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/$appId/secrets',
      data: {'name': name, 'value': value},
    );
    if (response.statusCode != 200 || response.data?['stored'] != true) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'Could not save application secret.',
      );
    }
  }

  Future<void> deleteSecret(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String name,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[A-Z_][A-Z0-9_]{0,127}$').hasMatch(name)) {
      throw const FormatException('Invalid application or secret name.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/secrets/$name',
    );
    if (response.statusCode != 200 || response.data?['deleted'] != true) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'Could not delete application secret.',
      );
    }
  }
}


extension LinuxHostingAgentBuilds on LinuxHostingAgentApi {
  Future<List<Map<String, dynamic>>> builds(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/builds',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'Could not load build history.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<void> cancelBuild(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String buildId,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(buildId)) {
      throw const FormatException('Invalid application or build identifier.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/$appId/builds/$buildId/cancel',
    );
    if (response.statusCode != 200 ||
        response.data?['cancel_requested'] != true) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not cancel the application build.',
      );
    }
  }
}

extension LinuxHostingAgentSftp on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> sftpStatus(
    LinuxHostingAgentConfig config,
  ) async {
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/sftp/status',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load SFTP service status.',
      );
    }
    return response.data!;
  }

  Future<void> setSftpEnabled(
    LinuxHostingAgentConfig config, {
    required bool enabled,
  }) async {
    final response = await _client(config).post<Map<String, dynamic>>(
      enabled ? 'api/sftp/enable' : 'api/sftp/disable',
    );
    if (response.statusCode != 200 ||
        response.data?['enabled'] != enabled) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not update SFTP service state.',
      );
    }
  }

  Future<List<Map<String, dynamic>>> sftpUsers(
    LinuxHostingAgentConfig config,
  ) async {
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/sftp/users',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load SFTP users.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> createSftpUser(
    LinuxHostingAgentConfig config, {
    required String username,
    required String password,
    bool writable = false,
  }) async {
    if (!RegExp(r'^[a-z][a-z0-9_-]{2,31}$').hasMatch(username)) {
      throw const FormatException('SFTP username must be 3–32 lowercase letters, digits, "_" or "-".');
    }
    if (password.runes.length < 16 || password.runes.length > 128 ||
        password.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw const FormatException('SFTP passwords must contain 16–128 characters and no control characters.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/sftp/users',
      data: {
        'username': username,
        'password': password,
        'writable': writable,
      },
    );
    if (response.statusCode != 200 || response.data?['user'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not create SFTP user.',
      );
    }
    return Map<String, dynamic>.from(response.data!['user'] as Map);
  }

  Future<Map<String, dynamic>> updateSftpUser(
    LinuxHostingAgentConfig config, {
    required String username,
    bool? enabled,
    bool? writable,
    String? password,
  }) async {
    if (!RegExp(r'^[a-z][a-z0-9_-]{2,31}$').hasMatch(username)) {
      throw const FormatException('Invalid SFTP username.');
    }
    if (enabled == null && writable == null && password == null) {
      throw const FormatException('Provide an SFTP account setting to update.');
    }
    if (password != null &&
        (password.runes.length < 16 || password.runes.length > 128 ||
         password.contains(RegExp(r'[\x00-\x1f\x7f]')))) {
      throw const FormatException('SFTP passwords must contain 16–128 characters and no control characters.');
    }
    final data = <String, dynamic>{
      if (enabled != null) 'enabled': enabled,
      if (writable != null) 'writable': writable,
      if (password != null) 'password': password,
    };
    final response = await _client(config).patch<Map<String, dynamic>>(
      'api/sftp/users/$username',
      data: data,
    );
    if (response.statusCode != 200 || response.data?['user'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not update SFTP user.',
      );
    }
    return Map<String, dynamic>.from(response.data!['user'] as Map);
  }

  Future<void> deleteSftpUser(
    LinuxHostingAgentConfig config, {
    required String username,
  }) async {
    if (!RegExp(r'^[a-z][a-z0-9_-]{2,31}}



extension LinuxHostingAgentResources on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> resourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> updateResourceLimits(
    LinuxHostingAgentConfig config, {
    required String appId,
    required int memoryMib,
    required double cpuCores,
    required int pids,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        memoryMib < 64 || cpuCores < 0.1 || pids < 16) {
      throw const FormatException('Invalid application resource limits.');
    }
    final response = await _client(config).put<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
      data: {
        'memory_mib': memoryMib,
        'cpu_cores': cpuCores,
        'pids': pids,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not save application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> resetResourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null ||
        response.data?['configured'] != false) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore host resource defaults.',
      );
    }
    return response.data!;
  }
}


extension LinuxHostingAgentMetrics on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> metrics(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not sample workload metrics.',
      );
    }
    return response.data!;
  }

  Future<List<Map<String, dynamic>>> metricsHistory(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 60,
    int? since,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 1000 || (since != null && since < 0)) {
      throw const FormatException('Invalid workload metrics history request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics/history',
      queryParameters: {
        'limit': limit,
        if (since != null) 'since': since,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload metrics history.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }
  Future<List<Map<String, dynamic>>> metricsAlerts(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 50,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 100) {
      throw const FormatException('Invalid workload alerts request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/alerts',
      queryParameters: {'limit': limit},
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload alerts.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

}

extension LinuxHostingAgentSchedules on LinuxHostingAgentApi {
  Future<List<Map<String, dynamic>>> schedules(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload schedules.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> createSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String action,
    required int intervalSeconds,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !const {'start', 'stop', 'restart'}.contains(action) ||
        intervalSeconds < 300 || intervalSeconds > 2592000) {
      throw const FormatException('Invalid workload schedule.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
      data: {'action': action, 'interval_seconds': intervalSeconds},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not create workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<Map<String, dynamic>> setScheduleEnabled(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
    required bool enabled,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).patch<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
      data: {'enabled': enabled},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not update workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<void> deleteSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
    );
    if (response.statusCode != 200 || response.data?['deleted'] != true) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not delete workload schedule.',
      );
    }
  }
}


extension LinuxHostingAgentBackups on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> restoreBackup(
    LinuxHostingAgentConfig config, {
    required String archivePath,
  }) async {
    final fileName = archivePath.split(RegExp(r'[/\\\\]')).last;
    if (!fileName.toLowerCase().endsWith('.zip')) {
      throw const FormatException('Select a PocketLink backup ZIP.');
    }
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(archivePath, filename: fileName),
    });
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/restore',
      data: form,
      options: Options(
        contentType: Headers.multipartFormDataContentType,
        sendTimeout: const Duration(minutes: 20),
      ),
    );
    if (response.statusCode != 200 || response.data?['application'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore the application backup.',
      );
    }
    return Map<String, dynamic>.from(response.data!['application'] as Map);
  }
}


extension LinuxHostingAgentGitHubDeploy on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> deployGitHub(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String repositoryUrl,
    required String branch,
    String? accessToken,
    required bool isStatic,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final uri = Uri.tryParse(repositoryUrl.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.toLowerCase() != 'github.com' ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty ||
        !RegExp(r'^/[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}/?$').hasMatch(uri.path)) {
      throw const FormatException('Use a GitHub repository URL in the form https://github.com/owner/repository.');
    }
    if (branch.trim().isEmpty || branch.trim().length > 128 ||
        branch.trim().contains(RegExp(r'[\s]'))) {
      throw const FormatException('Enter a valid Git branch name.');
    }
    final token = accessToken?.trim();
    if (token != null && token.isNotEmpty &&
        (token.length < 20 || token.length > 512 || token.contains(RegExp(r'\s')))) {
      throw const FormatException('GitHub access token must be 20–512 characters without spaces.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      isStatic ? 'api/apps/$appId/deploy/github' : 'api/apps/$appId/deploy/source/github',
      data: {
        'repository_url': repositoryUrl.trim(),
        'branch': branch.trim(),
        if (token != null && token.isNotEmpty) 'access_token': token,
      },
    );
    if (response.statusCode != 200 || response.data?['deployment'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'GitHub deployment failed.',
      );
    }
    return Map<String, dynamic>.from(response.data!['deployment'] as Map);
  }
}
).hasMatch(username)) {
      throw const FormatException('Invalid SFTP username.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/sftp/users/$username',
    );
    if (response.statusCode != 200 || response.data?['deleted'] != true) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not delete SFTP user.',
      );
    }
  }

  Future<List<Map<String, dynamic>>> sftpUserKeys(
    LinuxHostingAgentConfig config, {
    required String username,
  }) async {
    if (!RegExp(r'^[a-z][a-z0-9_-]{2,31}}



extension LinuxHostingAgentResources on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> resourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> updateResourceLimits(
    LinuxHostingAgentConfig config, {
    required String appId,
    required int memoryMib,
    required double cpuCores,
    required int pids,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        memoryMib < 64 || cpuCores < 0.1 || pids < 16) {
      throw const FormatException('Invalid application resource limits.');
    }
    final response = await _client(config).put<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
      data: {
        'memory_mib': memoryMib,
        'cpu_cores': cpuCores,
        'pids': pids,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not save application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> resetResourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null ||
        response.data?['configured'] != false) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore host resource defaults.',
      );
    }
    return response.data!;
  }
}


extension LinuxHostingAgentMetrics on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> metrics(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not sample workload metrics.',
      );
    }
    return response.data!;
  }

  Future<List<Map<String, dynamic>>> metricsHistory(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 60,
    int? since,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 1000 || (since != null && since < 0)) {
      throw const FormatException('Invalid workload metrics history request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics/history',
      queryParameters: {
        'limit': limit,
        if (since != null) 'since': since,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload metrics history.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }
  Future<List<Map<String, dynamic>>> metricsAlerts(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 50,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 100) {
      throw const FormatException('Invalid workload alerts request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/alerts',
      queryParameters: {'limit': limit},
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload alerts.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

}

extension LinuxHostingAgentSchedules on LinuxHostingAgentApi {
  Future<List<Map<String, dynamic>>> schedules(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload schedules.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> createSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String action,
    required int intervalSeconds,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !const {'start', 'stop', 'restart'}.contains(action) ||
        intervalSeconds < 300 || intervalSeconds > 2592000) {
      throw const FormatException('Invalid workload schedule.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
      data: {'action': action, 'interval_seconds': intervalSeconds},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not create workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<Map<String, dynamic>> setScheduleEnabled(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
    required bool enabled,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).patch<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
      data: {'enabled': enabled},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not update workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<void> deleteSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
    );
    if (response.statusCode != 200 || response.data?['deleted'] != true) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not delete workload schedule.',
      );
    }
  }
}


extension LinuxHostingAgentBackups on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> restoreBackup(
    LinuxHostingAgentConfig config, {
    required String archivePath,
  }) async {
    final fileName = archivePath.split(RegExp(r'[/\\\\]')).last;
    if (!fileName.toLowerCase().endsWith('.zip')) {
      throw const FormatException('Select a PocketLink backup ZIP.');
    }
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(archivePath, filename: fileName),
    });
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/restore',
      data: form,
      options: Options(
        contentType: Headers.multipartFormDataContentType,
        sendTimeout: const Duration(minutes: 20),
      ),
    );
    if (response.statusCode != 200 || response.data?['application'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore the application backup.',
      );
    }
    return Map<String, dynamic>.from(response.data!['application'] as Map);
  }
}


extension LinuxHostingAgentGitHubDeploy on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> deployGitHub(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String repositoryUrl,
    required String branch,
    String? accessToken,
    required bool isStatic,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final uri = Uri.tryParse(repositoryUrl.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.toLowerCase() != 'github.com' ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty ||
        !RegExp(r'^/[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}/?$').hasMatch(uri.path)) {
      throw const FormatException('Use a GitHub repository URL in the form https://github.com/owner/repository.');
    }
    if (branch.trim().isEmpty || branch.trim().length > 128 ||
        branch.trim().contains(RegExp(r'[\s]'))) {
      throw const FormatException('Enter a valid Git branch name.');
    }
    final token = accessToken?.trim();
    if (token != null && token.isNotEmpty &&
        (token.length < 20 || token.length > 512 || token.contains(RegExp(r'\s')))) {
      throw const FormatException('GitHub access token must be 20–512 characters without spaces.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      isStatic ? 'api/apps/$appId/deploy/github' : 'api/apps/$appId/deploy/source/github',
      data: {
        'repository_url': repositoryUrl.trim(),
        'branch': branch.trim(),
        if (token != null && token.isNotEmpty) 'access_token': token,
      },
    );
    if (response.statusCode != 200 || response.data?['deployment'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'GitHub deployment failed.',
      );
    }
    return Map<String, dynamic>.from(response.data!['deployment'] as Map);
  }
}
).hasMatch(username)) {
      throw const FormatException('Invalid SFTP username.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/sftp/users/$username/keys',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load SSH public keys.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> addSftpUserKey(
    LinuxHostingAgentConfig config, {
    required String username,
    required String publicKey,
  }) async {
    if (!RegExp(r'^[a-z][a-z0-9_-]{2,31}}



extension LinuxHostingAgentResources on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> resourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> updateResourceLimits(
    LinuxHostingAgentConfig config, {
    required String appId,
    required int memoryMib,
    required double cpuCores,
    required int pids,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        memoryMib < 64 || cpuCores < 0.1 || pids < 16) {
      throw const FormatException('Invalid application resource limits.');
    }
    final response = await _client(config).put<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
      data: {
        'memory_mib': memoryMib,
        'cpu_cores': cpuCores,
        'pids': pids,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not save application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> resetResourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null ||
        response.data?['configured'] != false) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore host resource defaults.',
      );
    }
    return response.data!;
  }
}


extension LinuxHostingAgentMetrics on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> metrics(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not sample workload metrics.',
      );
    }
    return response.data!;
  }

  Future<List<Map<String, dynamic>>> metricsHistory(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 60,
    int? since,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 1000 || (since != null && since < 0)) {
      throw const FormatException('Invalid workload metrics history request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics/history',
      queryParameters: {
        'limit': limit,
        if (since != null) 'since': since,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload metrics history.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }
  Future<List<Map<String, dynamic>>> metricsAlerts(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 50,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 100) {
      throw const FormatException('Invalid workload alerts request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/alerts',
      queryParameters: {'limit': limit},
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload alerts.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

}

extension LinuxHostingAgentSchedules on LinuxHostingAgentApi {
  Future<List<Map<String, dynamic>>> schedules(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload schedules.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> createSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String action,
    required int intervalSeconds,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !const {'start', 'stop', 'restart'}.contains(action) ||
        intervalSeconds < 300 || intervalSeconds > 2592000) {
      throw const FormatException('Invalid workload schedule.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
      data: {'action': action, 'interval_seconds': intervalSeconds},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not create workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<Map<String, dynamic>> setScheduleEnabled(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
    required bool enabled,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).patch<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
      data: {'enabled': enabled},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not update workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<void> deleteSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
    );
    if (response.statusCode != 200 || response.data?['deleted'] != true) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not delete workload schedule.',
      );
    }
  }
}


extension LinuxHostingAgentBackups on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> restoreBackup(
    LinuxHostingAgentConfig config, {
    required String archivePath,
  }) async {
    final fileName = archivePath.split(RegExp(r'[/\\\\]')).last;
    if (!fileName.toLowerCase().endsWith('.zip')) {
      throw const FormatException('Select a PocketLink backup ZIP.');
    }
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(archivePath, filename: fileName),
    });
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/restore',
      data: form,
      options: Options(
        contentType: Headers.multipartFormDataContentType,
        sendTimeout: const Duration(minutes: 20),
      ),
    );
    if (response.statusCode != 200 || response.data?['application'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore the application backup.',
      );
    }
    return Map<String, dynamic>.from(response.data!['application'] as Map);
  }
}


extension LinuxHostingAgentGitHubDeploy on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> deployGitHub(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String repositoryUrl,
    required String branch,
    String? accessToken,
    required bool isStatic,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final uri = Uri.tryParse(repositoryUrl.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.toLowerCase() != 'github.com' ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty ||
        !RegExp(r'^/[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}/?$').hasMatch(uri.path)) {
      throw const FormatException('Use a GitHub repository URL in the form https://github.com/owner/repository.');
    }
    if (branch.trim().isEmpty || branch.trim().length > 128 ||
        branch.trim().contains(RegExp(r'[\s]'))) {
      throw const FormatException('Enter a valid Git branch name.');
    }
    final token = accessToken?.trim();
    if (token != null && token.isNotEmpty &&
        (token.length < 20 || token.length > 512 || token.contains(RegExp(r'\s')))) {
      throw const FormatException('GitHub access token must be 20–512 characters without spaces.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      isStatic ? 'api/apps/$appId/deploy/github' : 'api/apps/$appId/deploy/source/github',
      data: {
        'repository_url': repositoryUrl.trim(),
        'branch': branch.trim(),
        if (token != null && token.isNotEmpty) 'access_token': token,
      },
    );
    if (response.statusCode != 200 || response.data?['deployment'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'GitHub deployment failed.',
      );
    }
    return Map<String, dynamic>.from(response.data!['deployment'] as Map);
  }
}
).hasMatch(username)) {
      throw const FormatException('Invalid SFTP username.');
    }
    if (publicKey.length < 80 || publicKey.length > 16384 ||
        publicKey.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw const FormatException('Provide a valid OpenSSH public key.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/sftp/users/$username/keys',
      data: {'public_key': publicKey},
    );
    if (response.statusCode != 200 || response.data?['key'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not add SSH public key.',
      );
    }
    return Map<String, dynamic>.from(response.data!['key'] as Map);
  }

  Future<void> deleteSftpUserKey(
    LinuxHostingAgentConfig config, {
    required String username,
    required String keyId,
  }) async {
    if (!RegExp(r'^[a-z][a-z0-9_-]{2,31}}



extension LinuxHostingAgentResources on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> resourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> updateResourceLimits(
    LinuxHostingAgentConfig config, {
    required String appId,
    required int memoryMib,
    required double cpuCores,
    required int pids,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        memoryMib < 64 || cpuCores < 0.1 || pids < 16) {
      throw const FormatException('Invalid application resource limits.');
    }
    final response = await _client(config).put<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
      data: {
        'memory_mib': memoryMib,
        'cpu_cores': cpuCores,
        'pids': pids,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not save application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> resetResourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null ||
        response.data?['configured'] != false) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore host resource defaults.',
      );
    }
    return response.data!;
  }
}


extension LinuxHostingAgentMetrics on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> metrics(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not sample workload metrics.',
      );
    }
    return response.data!;
  }

  Future<List<Map<String, dynamic>>> metricsHistory(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 60,
    int? since,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 1000 || (since != null && since < 0)) {
      throw const FormatException('Invalid workload metrics history request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics/history',
      queryParameters: {
        'limit': limit,
        if (since != null) 'since': since,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload metrics history.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }
  Future<List<Map<String, dynamic>>> metricsAlerts(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 50,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 100) {
      throw const FormatException('Invalid workload alerts request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/alerts',
      queryParameters: {'limit': limit},
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload alerts.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

}

extension LinuxHostingAgentSchedules on LinuxHostingAgentApi {
  Future<List<Map<String, dynamic>>> schedules(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload schedules.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> createSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String action,
    required int intervalSeconds,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !const {'start', 'stop', 'restart'}.contains(action) ||
        intervalSeconds < 300 || intervalSeconds > 2592000) {
      throw const FormatException('Invalid workload schedule.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
      data: {'action': action, 'interval_seconds': intervalSeconds},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not create workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<Map<String, dynamic>> setScheduleEnabled(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
    required bool enabled,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).patch<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
      data: {'enabled': enabled},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not update workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<void> deleteSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
    );
    if (response.statusCode != 200 || response.data?['deleted'] != true) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not delete workload schedule.',
      );
    }
  }
}


extension LinuxHostingAgentBackups on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> restoreBackup(
    LinuxHostingAgentConfig config, {
    required String archivePath,
  }) async {
    final fileName = archivePath.split(RegExp(r'[/\\\\]')).last;
    if (!fileName.toLowerCase().endsWith('.zip')) {
      throw const FormatException('Select a PocketLink backup ZIP.');
    }
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(archivePath, filename: fileName),
    });
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/restore',
      data: form,
      options: Options(
        contentType: Headers.multipartFormDataContentType,
        sendTimeout: const Duration(minutes: 20),
      ),
    );
    if (response.statusCode != 200 || response.data?['application'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore the application backup.',
      );
    }
    return Map<String, dynamic>.from(response.data!['application'] as Map);
  }
}


extension LinuxHostingAgentGitHubDeploy on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> deployGitHub(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String repositoryUrl,
    required String branch,
    String? accessToken,
    required bool isStatic,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final uri = Uri.tryParse(repositoryUrl.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.toLowerCase() != 'github.com' ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty ||
        !RegExp(r'^/[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}/?$').hasMatch(uri.path)) {
      throw const FormatException('Use a GitHub repository URL in the form https://github.com/owner/repository.');
    }
    if (branch.trim().isEmpty || branch.trim().length > 128 ||
        branch.trim().contains(RegExp(r'[\s]'))) {
      throw const FormatException('Enter a valid Git branch name.');
    }
    final token = accessToken?.trim();
    if (token != null && token.isNotEmpty &&
        (token.length < 20 || token.length > 512 || token.contains(RegExp(r'\s')))) {
      throw const FormatException('GitHub access token must be 20–512 characters without spaces.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      isStatic ? 'api/apps/$appId/deploy/github' : 'api/apps/$appId/deploy/source/github',
      data: {
        'repository_url': repositoryUrl.trim(),
        'branch': branch.trim(),
        if (token != null && token.isNotEmpty) 'access_token': token,
      },
    );
    if (response.statusCode != 200 || response.data?['deployment'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'GitHub deployment failed.',
      );
    }
    return Map<String, dynamic>.from(response.data!['deployment'] as Map);
  }
}
).hasMatch(username) ||
        !RegExp(r'^[a-f0-9]{32}}



extension LinuxHostingAgentResources on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> resourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> updateResourceLimits(
    LinuxHostingAgentConfig config, {
    required String appId,
    required int memoryMib,
    required double cpuCores,
    required int pids,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        memoryMib < 64 || cpuCores < 0.1 || pids < 16) {
      throw const FormatException('Invalid application resource limits.');
    }
    final response = await _client(config).put<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
      data: {
        'memory_mib': memoryMib,
        'cpu_cores': cpuCores,
        'pids': pids,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not save application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> resetResourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null ||
        response.data?['configured'] != false) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore host resource defaults.',
      );
    }
    return response.data!;
  }
}


extension LinuxHostingAgentMetrics on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> metrics(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not sample workload metrics.',
      );
    }
    return response.data!;
  }

  Future<List<Map<String, dynamic>>> metricsHistory(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 60,
    int? since,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 1000 || (since != null && since < 0)) {
      throw const FormatException('Invalid workload metrics history request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics/history',
      queryParameters: {
        'limit': limit,
        if (since != null) 'since': since,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload metrics history.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }
  Future<List<Map<String, dynamic>>> metricsAlerts(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 50,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 100) {
      throw const FormatException('Invalid workload alerts request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/alerts',
      queryParameters: {'limit': limit},
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload alerts.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

}

extension LinuxHostingAgentSchedules on LinuxHostingAgentApi {
  Future<List<Map<String, dynamic>>> schedules(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload schedules.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> createSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String action,
    required int intervalSeconds,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !const {'start', 'stop', 'restart'}.contains(action) ||
        intervalSeconds < 300 || intervalSeconds > 2592000) {
      throw const FormatException('Invalid workload schedule.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
      data: {'action': action, 'interval_seconds': intervalSeconds},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not create workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<Map<String, dynamic>> setScheduleEnabled(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
    required bool enabled,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).patch<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
      data: {'enabled': enabled},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not update workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<void> deleteSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
    );
    if (response.statusCode != 200 || response.data?['deleted'] != true) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not delete workload schedule.',
      );
    }
  }
}


extension LinuxHostingAgentBackups on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> restoreBackup(
    LinuxHostingAgentConfig config, {
    required String archivePath,
  }) async {
    final fileName = archivePath.split(RegExp(r'[/\\\\]')).last;
    if (!fileName.toLowerCase().endsWith('.zip')) {
      throw const FormatException('Select a PocketLink backup ZIP.');
    }
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(archivePath, filename: fileName),
    });
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/restore',
      data: form,
      options: Options(
        contentType: Headers.multipartFormDataContentType,
        sendTimeout: const Duration(minutes: 20),
      ),
    );
    if (response.statusCode != 200 || response.data?['application'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore the application backup.',
      );
    }
    return Map<String, dynamic>.from(response.data!['application'] as Map);
  }
}


extension LinuxHostingAgentGitHubDeploy on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> deployGitHub(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String repositoryUrl,
    required String branch,
    String? accessToken,
    required bool isStatic,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final uri = Uri.tryParse(repositoryUrl.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.toLowerCase() != 'github.com' ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty ||
        !RegExp(r'^/[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}/?$').hasMatch(uri.path)) {
      throw const FormatException('Use a GitHub repository URL in the form https://github.com/owner/repository.');
    }
    if (branch.trim().isEmpty || branch.trim().length > 128 ||
        branch.trim().contains(RegExp(r'[\s]'))) {
      throw const FormatException('Enter a valid Git branch name.');
    }
    final token = accessToken?.trim();
    if (token != null && token.isNotEmpty &&
        (token.length < 20 || token.length > 512 || token.contains(RegExp(r'\s')))) {
      throw const FormatException('GitHub access token must be 20–512 characters without spaces.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      isStatic ? 'api/apps/$appId/deploy/github' : 'api/apps/$appId/deploy/source/github',
      data: {
        'repository_url': repositoryUrl.trim(),
        'branch': branch.trim(),
        if (token != null && token.isNotEmpty) 'access_token': token,
      },
    );
    if (response.statusCode != 200 || response.data?['deployment'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'GitHub deployment failed.',
      );
    }
    return Map<String, dynamic>.from(response.data!['deployment'] as Map);
  }
}
).hasMatch(keyId)) {
      throw const FormatException('Invalid SFTP account or SSH key identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/sftp/users/$username/keys/$keyId',
    );
    if (response.statusCode != 200 || response.data?['deleted'] != true) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not revoke SSH public key.',
      );
    }
  }
}



extension LinuxHostingAgentResources on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> resourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> updateResourceLimits(
    LinuxHostingAgentConfig config, {
    required String appId,
    required int memoryMib,
    required double cpuCores,
    required int pids,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        memoryMib < 64 || cpuCores < 0.1 || pids < 16) {
      throw const FormatException('Invalid application resource limits.');
    }
    final response = await _client(config).put<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
      data: {
        'memory_mib': memoryMib,
        'cpu_cores': cpuCores,
        'pids': pids,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not save application resource limits.',
      );
    }
    return response.data!;
  }

  Future<Map<String, dynamic>> resetResourceLimits(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/resource-limits',
    );
    if (response.statusCode != 200 || response.data == null ||
        response.data?['configured'] != false) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore host resource defaults.',
      );
    }
    return response.data!;
  }
}


extension LinuxHostingAgentMetrics on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> metrics(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not sample workload metrics.',
      );
    }
    return response.data!;
  }

  Future<List<Map<String, dynamic>>> metricsHistory(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 60,
    int? since,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 1000 || (since != null && since < 0)) {
      throw const FormatException('Invalid workload metrics history request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/metrics/history',
      queryParameters: {
        'limit': limit,
        if (since != null) 'since': since,
      },
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload metrics history.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }
  Future<List<Map<String, dynamic>>> metricsAlerts(
    LinuxHostingAgentConfig config,
    String appId, {
    int limit = 50,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        limit < 1 || limit > 100) {
      throw const FormatException('Invalid workload alerts request.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/alerts',
      queryParameters: {'limit': limit},
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload alerts.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

}

extension LinuxHostingAgentSchedules on LinuxHostingAgentApi {
  Future<List<Map<String, dynamic>>> schedules(
    LinuxHostingAgentConfig config,
    String appId,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final response = await _client(config).get<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
    );
    if (response.statusCode != 200 || response.data == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not load workload schedules.',
      );
    }
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> createSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String action,
    required int intervalSeconds,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !const {'start', 'stop', 'restart'}.contains(action) ||
        intervalSeconds < 300 || intervalSeconds > 2592000) {
      throw const FormatException('Invalid workload schedule.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/$appId/schedules',
      data: {'action': action, 'interval_seconds': intervalSeconds},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not create workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<Map<String, dynamic>> setScheduleEnabled(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
    required bool enabled,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).patch<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
      data: {'enabled': enabled},
    );
    if (response.statusCode != 200 || response.data?['schedule'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not update workload schedule.',
      );
    }
    return Map<String, dynamic>.from(response.data!['schedule'] as Map);
  }

  Future<void> deleteSchedule(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String scheduleId,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scheduleId)) {
      throw const FormatException('Invalid workload schedule identifier.');
    }
    final response = await _client(config).delete<Map<String, dynamic>>(
      'api/apps/$appId/schedules/$scheduleId',
    );
    if (response.statusCode != 200 || response.data?['deleted'] != true) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not delete workload schedule.',
      );
    }
  }
}


extension LinuxHostingAgentBackups on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> restoreBackup(
    LinuxHostingAgentConfig config, {
    required String archivePath,
  }) async {
    final fileName = archivePath.split(RegExp(r'[/\\\\]')).last;
    if (!fileName.toLowerCase().endsWith('.zip')) {
      throw const FormatException('Select a PocketLink backup ZIP.');
    }
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(archivePath, filename: fileName),
    });
    final response = await _client(config).post<Map<String, dynamic>>(
      'api/apps/restore',
      data: form,
      options: Options(
        contentType: Headers.multipartFormDataContentType,
        sendTimeout: const Duration(minutes: 20),
      ),
    );
    if (response.statusCode != 200 || response.data?['application'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ??
            'Could not restore the application backup.',
      );
    }
    return Map<String, dynamic>.from(response.data!['application'] as Map);
  }
}


extension LinuxHostingAgentGitHubDeploy on LinuxHostingAgentApi {
  Future<Map<String, dynamic>> deployGitHub(
    LinuxHostingAgentConfig config, {
    required String appId,
    required String repositoryUrl,
    required String branch,
    String? accessToken,
    required bool isStatic,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(appId)) {
      throw const FormatException('Invalid Linux-hosted application identifier.');
    }
    final uri = Uri.tryParse(repositoryUrl.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.toLowerCase() != 'github.com' ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty ||
        !RegExp(r'^/[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}/?$').hasMatch(uri.path)) {
      throw const FormatException('Use a GitHub repository URL in the form https://github.com/owner/repository.');
    }
    if (branch.trim().isEmpty || branch.trim().length > 128 ||
        branch.trim().contains(RegExp(r'[\s]'))) {
      throw const FormatException('Enter a valid Git branch name.');
    }
    final token = accessToken?.trim();
    if (token != null && token.isNotEmpty &&
        (token.length < 20 || token.length > 512 || token.contains(RegExp(r'\s')))) {
      throw const FormatException('GitHub access token must be 20–512 characters without spaces.');
    }
    final response = await _client(config).post<Map<String, dynamic>>(
      isStatic ? 'api/apps/$appId/deploy/github' : 'api/apps/$appId/deploy/source/github',
      data: {
        'repository_url': repositoryUrl.trim(),
        'branch': branch.trim(),
        if (token != null && token.isNotEmpty) 'access_token': token,
      },
    );
    if (response.statusCode != 200 || response.data?['deployment'] is! Map) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: response.data?['detail'] as String? ?? 'GitHub deployment failed.',
      );
    }
    return Map<String, dynamic>.from(response.data!['deployment'] as Map);
  }
}
