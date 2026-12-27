class HostedApplication {
  const HostedApplication({required this.id, required this.name, required this.slug,
    required this.runtime, required this.sourceType, required this.state,
    this.workloadType = 'web',
    required this.createdAt, required this.updatedAt, this.sourceLabel});
  final String id, name, slug, runtime, sourceType, state;
  final String workloadType;
  final String? sourceLabel;
  final DateTime createdAt, updatedAt;

  factory HostedApplication.fromJson(Map<String, dynamic> json) {
    int time(String key) => json[key] is num ? (json[key] as num).toInt() : 0;
    return HostedApplication(
      id: json['id'] as String, name: json['name'] as String,
      slug: json['slug'] as String, runtime: json['runtime'] as String,
      sourceType: json['source_type'] as String, state: json['state'] as String,
      workloadType: json['workload_type'] as String? ?? 'web',
      sourceLabel: json['source_label'] as String?,
      createdAt: DateTime.fromMillisecondsSinceEpoch(time('created_at')),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(time('updated_at')),
    );
  }
}


class HostingRuntimeAvailability {
  const HostingRuntimeAvailability({
    required this.id,
    required this.available,
    this.reason,
  });

  final String id;
  final bool available;
  final String? reason;

  factory HostingRuntimeAvailability.fromJson(Map<String, dynamic> json) =>
      HostingRuntimeAvailability(
        id: json['id'] as String? ?? '',
        available: json['available'] == true,
        reason: json['reason'] as String?,
      );
}

class HostingAccessCapabilities {
  const HostingAccessCapabilities({
    required this.platform,
    required this.workspaceConsole,
    required this.environmentSecrets,
    required this.interactiveShell,
    required this.processExecution,
    required this.ssh,
    required this.sftp,
    this.sshReason,
  });

  final String platform;
  final bool workspaceConsole, environmentSecrets, interactiveShell, processExecution, ssh, sftp;
  final String? sshReason;

  factory HostingAccessCapabilities.fromJson(Map<String, dynamic> json) =>
      HostingAccessCapabilities(
        platform: json['platform'] as String? ?? 'unknown',
        workspaceConsole: json['workspace_console'] == true,
        environmentSecrets: json['environment_secrets'] == true,
        interactiveShell: json['interactive_shell'] == true,
        processExecution: json['process_execution'] == true,
        ssh: json['ssh'] == true,
        sftp: json['sftp'] == true,
        sshReason: json['ssh_reason'] as String?,
      );
}

class HostedDeployment {
  const HostedDeployment({
    required this.id,
    required this.appId,
    required this.fileCount,
    required this.expandedBytes,
    required this.createdAt,
    this.active = false,
    this.rolledBack = false,
  });

  final String id, appId;
  final int fileCount;
  final int expandedBytes;
  final DateTime createdAt;
  final bool active, rolledBack;

  factory HostedDeployment.fromJson(Map<String, dynamic> json) {
    int number(String key) => json[key] is num ? (json[key] as num).toInt() : 0;
    return HostedDeployment(
      id: json['id'] as String,
      appId: json['app_id'] as String,
      fileCount: number('file_count'),
      expandedBytes: number('expanded_bytes'),
      createdAt: DateTime.fromMillisecondsSinceEpoch(number('created_at')),
      active: json['active'] == true || json['state'] == 'active',
      rolledBack: json['rolled_back'] == true,
    );
  }
}
