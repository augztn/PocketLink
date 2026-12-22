class HostedApplication {
  const HostedApplication({required this.id, required this.name, required this.slug,
    required this.runtime, required this.sourceType, required this.state,
    required this.createdAt, required this.updatedAt, this.sourceLabel});
  final String id, name, slug, runtime, sourceType, state;
  final String? sourceLabel;
  final DateTime createdAt, updatedAt;

  factory HostedApplication.fromJson(Map<String, dynamic> json) {
    int time(String key) => json[key] is num ? (json[key] as num).toInt() : 0;
    return HostedApplication(
      id: json['id'] as String, name: json['name'] as String,
      slug: json['slug'] as String, runtime: json['runtime'] as String,
      sourceType: json['source_type'] as String, state: json['state'] as String,
      sourceLabel: json['source_label'] as String?,
      createdAt: DateTime.fromMillisecondsSinceEpoch(time('created_at')),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(time('updated_at')),
    );
  }
}
