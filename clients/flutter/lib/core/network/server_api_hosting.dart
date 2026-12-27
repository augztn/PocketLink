part of 'server_api.dart';

extension ServerApiHosting on ServerApi {
  Future<List<HostingRuntimeAvailability>> listHostingRuntimes() async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/hosting/runtimes',
      options: Options(extra: {'pocketlink.priority': 'background'}),
    );
    final items = response.data?['items'];
    if (items is! List) {
      throw const FormatException('Invalid hosting runtime catalog response.');
    }
    return items.whereType<Map>()
        .map((item) => HostingRuntimeAvailability.fromJson(Map<String, dynamic>.from(item)))
        .toList(growable: false);
  }

  Future<List<HostedApplication>> listHostedApplications({int limit = 50}) async {
    final response = await _dio.get<Map<String, dynamic>>('/api/hosting/apps',
      queryParameters: {'limit': limit.clamp(1, 100)},
      options: Options(extra: {'pocketlink.priority': 'background'}));
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
      .map((item) => HostedApplication.fromJson(Map<String, dynamic>.from(item)))
      .toList(growable: false);
  }

  Future<HostedApplication> createHostedApplication({
    required String name, required String slug, required String runtime,
    required String sourceType, String? sourceLabel,
    String workloadType = 'web',
  }) async {
    final response = await _dio.post<Map<String, dynamic>>('/api/hosting/apps', data: {
      'name': name, 'slug': slug, 'runtime': runtime, 'source_type': sourceType,
      'workload_type': workloadType,
      if (sourceLabel != null && sourceLabel.trim().isNotEmpty) 'source_label': sourceLabel.trim(),
    });
    final app = response.data?['app'];
    if (app is! Map) throw const FormatException('Invalid application record from host.');
    return HostedApplication.fromJson(Map<String, dynamic>.from(app));
  }

  Future<HostingAccessCapabilities> getHostingAccessCapabilities() async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/hosting/terminal/capabilities',
      options: Options(extra: {'pocketlink.priority': 'background'}),
    );
    final data = response.data;
    if (data == null) throw const FormatException('Invalid hosting capabilities response.');
    return HostingAccessCapabilities.fromJson(data);
  }

  Future<String> runHostedWorkspaceCommand({
    required String appId,
    required String command,
    String path = '.',
    String? content,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/hosting/apps/$appId/terminal',
      data: {'command': command, 'path': path, if (content != null) 'content': content},
    );
    final output = response.data?['output'];
    if (output is! String) {
      throw const FormatException('Invalid workspace console response from host.');
    }
    return output;
  }

  Future<List<String>> listHostedSecretNames(String appId) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/hosting/apps/$appId/secrets',
      options: Options(extra: {'pocketlink.priority': 'background'}),
    );
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<String>().toList(growable: false);
  }

  Future<List<String>> putHostedSecret({
    required String appId,
    required String key,
    required String value,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/hosting/apps/$appId/secrets',
      data: {'key': key, 'value': value},
    );
    final items = response.data?['items'];
    if (items is! List) throw const FormatException('Invalid hosting secret response.');
    return items.whereType<String>().toList(growable: false);
  }

  Future<void> deleteHostedSecret({
    required String appId,
    required String key,
  }) async {
    await _dio.delete<void>('/api/hosting/apps/$appId/secrets/${Uri.encodeComponent(key)}');
  }

  Future<void> deleteHostedApplication(String id) async {
    await _dio.delete<void>('/api/hosting/apps/$id');
  }

  Future<HostedDeployment> deployStaticHostedApplication({
    required String appId,
    required String archivePath,
  }) async {
    final filename = archivePath.split(RegExp(r'[/\\\\]')).last;
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(archivePath, filename: filename),
    });
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/hosting/apps/$appId/deployments',
      data: form,
      options: Options(contentType: Headers.multipartFormDataContentType),
    );
    final deployment = response.data?['deployment'];
    if (deployment is! Map) {
      throw const FormatException('Invalid deployment response from host.');
    }
    return HostedDeployment.fromJson(Map<String, dynamic>.from(deployment));
  }

  Future<HostedDeployment> deployGitHubStaticHostedApplication({
    required String appId,
    required String repositoryUrl,
    String branch = 'main',
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/hosting/apps/$appId/deployments/github',
      data: {'repository_url': repositoryUrl.trim(), 'branch': branch.trim()},
    );
    final deployment = response.data?['deployment'];
    if (deployment is! Map) {
      throw const FormatException('Invalid GitHub deployment response from host.');
    }
    return HostedDeployment.fromJson(Map<String, dynamic>.from(deployment));
  }

  Future<List<HostedDeployment>> listHostedDeployments(String appId) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/hosting/apps/$appId/deployments',
      options: Options(extra: {'pocketlink.priority': 'background'}),
    );
    final items = response.data?['items'];
    if (items is! List) return const [];
    return items.whereType<Map>()
        .map((item) => HostedDeployment.fromJson(Map<String, dynamic>.from(item)))
        .toList(growable: false);
  }

  Future<List<int>> downloadHostedApplicationBackup({
    required String appId,
  }) async {
    final response = await _dio.get<List<int>>(
      '/api/hosting/apps/$appId/backup',
      options: Options(
        responseType: ResponseType.bytes,
        receiveTimeout: const Duration(minutes: 3),
        extra: {'pocketlink.priority': 'background'},
      ),
    );
    final bytes = response.data;
    if (bytes == null || bytes.isEmpty) {
      throw const FormatException('The host returned an empty backup archive.');
    }
    return bytes;
  }

  Future<HostedDeployment> restoreHostedApplicationBackup({
    required String appId,
    required String archivePath,
  }) async {
    final filename = archivePath.split(RegExp(r'[/\\\\]')).last;
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(archivePath, filename: filename),
    });
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/hosting/apps/$appId/backup',
      data: form,
      options: Options(
        contentType: Headers.multipartFormDataContentType,
        sendTimeout: const Duration(minutes: 3),
        receiveTimeout: const Duration(minutes: 3),
      ),
    );
    final deployment = response.data?['deployment'];
    if (deployment is! Map) {
      throw const FormatException('Invalid hosting backup restore response.');
    }
    return HostedDeployment.fromJson(Map<String, dynamic>.from(deployment));
  }

  Future<HostedDeployment> rollbackHostedApplication({
    required String appId,
    required String releaseId,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/hosting/apps/$appId/rollback',
      data: {'release_id': releaseId},
    );
    final deployment = response.data?['deployment'];
    if (deployment is! Map) {
      throw const FormatException('Invalid rollback response from host.');
    }
    return HostedDeployment.fromJson(Map<String, dynamic>.from(deployment));
  }
}
