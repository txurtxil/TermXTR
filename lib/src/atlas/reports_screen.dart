import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'report.dart';

class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key});

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  List<File> _pdfs = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final all = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.pdf'))
          .toList();
      all.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      if (mounted) setState(() => _pdfs = all);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Informes PDF')),
      body: _pdfs.isEmpty
          ? const Center(child: Text('Sin informes todavia'))
          : ListView(
              children: [
                for (final f in _pdfs)
                  ListTile(
                    leading: const Icon(Icons.picture_as_pdf),
                    title: Text(f.path.split('/').last),
                    subtitle: Text('${(f.lengthSync() / 1024).round()} KB'),
                    trailing: const Icon(Icons.ios_share),
                    onTap: () => shareReport(f),
                  ),
              ],
            ),
    );
  }
}
