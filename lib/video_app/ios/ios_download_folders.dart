import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;

import '../../features/download/data/download_directory_service.dart';
import '../../features/download/data/repositories/download_manager.dart';
import '../../features/download/data/saf_download_writer.dart';
import '../../features/download/domain/entities/download_failure.dart';
import '../../features/download/domain/entities/download_task.dart';

const _files = MethodChannel('app.videomusic.player/files');

class IosDownloadFolders {
  IosDownloadFolders(this.settings);

  final Box settings;
  static const _key = 'ios.downloadFolder.v1';
  Map? get _selection => settings.get(_key) as Map?;
  String? get id => _selection?['id'] as String?;
  String? get name => _selection?['name'] as String?;

  Future<bool> pick() async {
    final value = await _files.invokeMapMethod<String, String>(
      'pickDownloadFolder',
    );
    if (value == null) return false;
    if (value['id']?.isNotEmpty != true || value['name']?.isNotEmpty != true) {
      throw const FormatException('无法保存授权，请重新选择下载文件夹');
    }
    await settings.put(_key, {'id': value['id']!, 'name': value['name']!});
    return true;
  }

  Future<void> reset() => settings.delete(_key);

  Future<void> check(String id) =>
      _files.invokeMethod<void>('checkDownloadFolder', id);

  Future<String?> publishedLocation(String source) =>
      _files.invokeMethod<String>('publishedDownloadLocation', source);
}

DownloadFailure _failure(Object error) {
  final permission = error is PlatformException && error.code == 'permission';
  return DownloadFailure(
    kind: permission
        ? DownloadFailureKind.storagePermission
        : DownloadFailureKind.disk,
    message: error is PlatformException && error.message != null
        ? error.message!
        : '写入下载文件夹失败，请重试',
    detail: error.toString(),
  );
}

class _IosFolderWriter extends SafDownloadWriter {
  static File marker(File file) => File(p.join(file.parent.path, '.verified'));

  @override
  Future<SafWriteResult> commit({
    required File stagingFile,
    required String relativePath,
    required String fileName,
  }) async {
    try {
      final bytes = await stagingFile.length();
      final pending = marker(stagingFile);
      await pending.writeAsString('$bytes', flush: true);
      final parts = relativePath.split('/');
      final result = await _files.invokeMapMethod<String, dynamic>(
        'publishDownload',
        {
          'id': parts.first,
          'folders': parts.skip(1).toList(),
          'source': stagingFile.path,
          'name': fileName,
          'bytes': bytes,
        },
      );
      if (result?['bytes'] != bytes || bytes == 0) {
        throw const FileSystemException('文件提供者没有确认完整写入');
      }
      return SafWriteResult(
        documentUri: stagingFile.path,
        displayName: result!['name'] as String,
        bytes: bytes,
        stagingRemoved: false,
      );
    } catch (error) {
      throw SafDownloadException(_failure(error));
    }
  }
}

class IosDownloadManager extends DownloadManager {
  IosDownloadManager({
    required this.folders,
    required this.supportDirectory,
    super.dio,
    super.urlResolver,
    super.freeSpaceProbe,
    super.directoryService,
  }) : super(safWriter: _IosFolderWriter());

  final IosDownloadFolders folders;
  final Directory supportDirectory;

  @override
  String? get newDownloadDestinationId => folders.id;

  Directory _mirror(DownloadTask task) {
    final key = sha256.convert(
      utf8.encode('${task.id}\u0000${task.createdAt.microsecondsSinceEpoch}'),
    );
    return Directory(
      p.join(supportDirectory.path, 'LukMusicDownloadedAudio', '$key'),
    );
  }

  @override
  Future<DownloadDestination> resolveTaskDestination(
    DownloadTask task, {
    bool create = true,
  }) async {
    final id = task.destinationId;
    if (id == null || task.isOfflineCache) {
      return FileSystemDownloadDestination(
        await directoryService.targetDirectory(
          task.platform,
          task.quality,
          create: create,
        ),
      );
    }
    try {
      final mirror = _mirror(task);
      if (create) {
        await folders.check(id);
        await mirror.create(recursive: true);
      }
      return SafDownloadDestination(
        stagingDirectory: mirror,
        relativePath:
            '$id/${task.platform.name}/${task.quality.isLossless ? 'flac' : 'mp3'}',
        treeName: id,
      );
    } catch (error) {
      return UnusableDownloadDestination(_failure(error));
    }
  }

  @override
  Stream<DownloadProgress> download(DownloadTask task) async* {
    if (task.destinationId != null && !task.isOfflineCache) {
      // 发布失败或提交后进程退出时，已校验的完整副本可以直接重发。
      final file = File(p.join(_mirror(task).path, task.fileName));
      final pending = _IosFolderWriter.marker(file);
      try {
        if (await pending.exists() &&
            await file.exists() &&
            int.tryParse(await pending.readAsString()) == await file.length()) {
          final target = await resolveTaskDestination(task);
          if (target is UnusableDownloadDestination) {
            throw SafDownloadException(target.failure);
          }
          final result = await safWriter!.commit(
            stagingFile: file,
            relativePath: (target as SafDownloadDestination).relativePath,
            fileName: task.fileName,
          );
          yield DownloadProgress(
            taskId: task.id,
            downloadedBytes: result.bytes,
            totalBytes: result.bytes,
            progress: 1,
            completed: true,
            filePath: file.path,
          );
          return;
        }
      } catch (error) {
        final failure = error is SafDownloadException
            ? error.failure
            : _failure(error);
        yield DownloadProgress(
          taskId: task.id,
          downloadedBytes: task.downloadedBytes,
          totalBytes: task.totalBytes ?? 0,
          progress: task.progress,
          failure: failure,
          error: failure.message,
          filePath: file.path,
        );
        return;
      }
    }
    yield* super.download(task);
  }

  @override
  Future<bool> deleteDownloadedFile(DownloadTask task) async {
    if (task.destinationId == null || task.filePath == null) {
      return super.deleteDownloadedFile(task);
    }
    try {
      await _files.invokeMethod<void>('deletePublishedDownload', task.filePath);
      if (!await super.deleteDownloadedFile(task)) return false;
      await _removeMarker(task);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _removeMarker(DownloadTask task) async {
    final mirror = _mirror(task);
    final pending = _IosFolderWriter.marker(
      File(p.join(mirror.path, task.fileName)),
    );
    if (await pending.exists()) await pending.delete();
    if (await mirror.exists() && await mirror.list().isEmpty) {
      await mirror.delete();
    }
  }

  @override
  Future<void> discardPartialFile(DownloadTask task) async {
    if (task.destinationId != null) {
      final file = File(p.join(_mirror(task).path, task.fileName));
      try {
        if (await _IosFolderWriter.marker(file).exists()) {
          await _files.invokeMethod<void>('deletePublishedDownload', file.path);
        }
      } catch (_) {
        // 文件提供者仍可能离线，已导出的用户文件留在原目录。
      }
    }
    await super.discardPartialFile(task);
    if (task.destinationId != null) {
      try {
        await _removeMarker(task);
      } on FileSystemException {
        // 已取消的任务无需因文件提供者或正在结束的写入阻塞队列。
      }
    }
  }
}

class IosDownloadFolderSheet extends StatefulWidget {
  const IosDownloadFolderSheet({
    super.key,
    required this.folders,
    required this.defaultPath,
  });
  final IosDownloadFolders folders;
  final String defaultPath;

  @override
  State<IosDownloadFolderSheet> createState() => _IosDownloadFolderSheetState();
}

class _IosDownloadFolderSheetState extends State<IosDownloadFolderSheet> {
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    unawaited(
      _run(() async {
        final id = widget.folders.id;
        if (id != null) await widget.folders.check(id);
      }),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) {
        error = e is PlatformException
            ? e.message ?? '文件夹不可用，请重新选择'
            : '无法更新下载文件夹，请重试';
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final folders = widget.folders;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('存储位置', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 16),
            SelectableText(folders.name ?? widget.defaultPath),
            const SizedBox(height: 8),
            Text(
              folders.id == null
                  ? '打开“文件”App → 浏览 → 我的 iPhone → LukMusic → downloads 查看默认下载。'
                  : '新加入的下载将保存到此文件夹。应用内保留一份用于离线播放。',
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: busy
                  ? null
                  : () => _run(() async {
                      if (!await folders.pick() && folders.id != null) {
                        await folders.check(folders.id!);
                      }
                    }),
              icon: const Icon(Icons.folder_open),
              label: const Text('选择下载文件夹'),
            ),
            if (folders.id != null)
              TextButton(
                onPressed: busy ? null : () => _run(folders.reset),
                child: const Text('恢复默认下载位置'),
              ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
  }
}
