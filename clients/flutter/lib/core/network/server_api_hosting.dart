part of 'server_api.dart';

extension ServerApiHosting on ServerApi {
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
  }) async {
    final response = await _dio.post<Map<String, dynamic>>('/api/hosting/apps', data: {
      'name': name, 'slug': slug, 'runtime': runtime, 'source_type': sourceType,
      if (sourceLabel != null && sourceLabel.trim().isNotEmpty) 'source_label': sourceLabel.trim(),
    });
    final app = response.data?['app'];
    if (app is! Map) throw const FormatException('Invalid application record from host.');
    return HostedApplication.fromJson(Map<String, dynamic>.from(app));
  }

  Future<void> deleteHostedApplication(String id) async {
    await _dio.delete<void>('/api/hosting/apps/$id');
  }
}
