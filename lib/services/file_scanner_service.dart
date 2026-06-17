import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:epub_pro/epub_pro.dart';
import 'package:uuid/uuid.dart';
import 'package:pdfx/pdfx.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/book_model.dart';
import '../database/database_helper.dart';

class FileScannerService {
  final DatabaseHelper _db = DatabaseHelper();
  final _uuid = const Uuid();

  static const String _savedPathsKey = 'scanned_folders';

  static const List<String> supportedExtensions = [
    'pdf', 'epub', 'docx', 'pptx',
    'doc', 'ppt', 'xlsx', 'xls'
  ];

  // ==================== KAYITLI KLASÖR YÖNETİMİ ====================

  Future<List<String>> getUserAddedPaths() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_savedPathsKey) ?? [];
  }

  Future<void> addUserPath(String path) async {
    final prefs = await SharedPreferences.getInstance();
    List<String> paths = prefs.getStringList(_savedPathsKey) ?? [];
    if (!paths.contains(path)) {
      paths.add(path);
      await prefs.setStringList(_savedPathsKey, paths);
    }
  }

  Future<void> removeUserPath(String path) async {
    final prefs = await SharedPreferences.getInstance();
    List<String> paths = prefs.getStringList(_savedPathsKey) ?? [];
    paths.remove(path);
    await prefs.setStringList(_savedPathsKey, paths);
  }

  Future<void> clearUserPaths() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_savedPathsKey);
  }

  // ==================== TARAMA METODLARI ====================

  Future<List<String>> getAllScanPaths() async {
    List<String> paths = [];

    final downloadsPath = await _getDownloadsPath();
    if (downloadsPath != null && await Directory(downloadsPath).exists()) {
      paths.add(downloadsPath);
    }

    final userPaths = await getUserAddedPaths();
    for (var path in userPaths) {
      if (await Directory(path).exists() && !paths.contains(path)) {
        paths.add(path);
      }
    }

    return paths;
  }

  Future<List<Book>> scanLibrary() async {
    List<Book> foundBooks = [];
    List<String> scannedPaths = [];

    try {
      final allPaths = await getAllScanPaths();
      debugPrint('📂 Taranacak klasörler: ${allPaths.join(', ')}');

      for (var path in allPaths) {
        final dir = Directory(path);
        if (await dir.exists()) {
          final books = await _scanDirectory(dir);
          foundBooks.addAll(books);
          scannedPaths.addAll(books.map((b) => b.filePath));
        }
      }
      await _cleanupDeletedBooks(scannedPaths);
    } catch (e) {
      debugPrint('❌ Tarama hatası: $e');
    }
    return foundBooks;
  }

  Future<List<Book>> scanDirectory(String path) async {
    final dir = Directory(path);
    if (!await dir.exists()) {
      debugPrint('❌ Klasör bulunamadı: $path');
      return [];
    }

    debugPrint('📂 Özel tarama başladı: $path');
    final books = await _scanDirectory(dir);
    debugPrint('✅ Özel tarama tamamlandı: ${books.length} dosya bulundu');
    return books;
  }

  // ✅ YENİ: Kütüphaneyi tamamen temizle
  Future<void> clearLibrary() async {
    try {
      // 1. Veritabanındaki tüm kitapları sil
      await _db.deleteAllBooks();

      // 2. Kapak resimlerini sil
      final appDir = await getApplicationDocumentsDirectory();
      final coversDir = Directory('${appDir.path}/covers');
      if (await coversDir.exists()) {
        await coversDir.delete(recursive: true);
        debugPrint('🗑️ Kapak resimleri silindi.');
      }

      // 3. Kaydedilmiş klasör yollarını temizle (opsiyonel)
      await clearUserPaths();

      debugPrint('✅ Kütüphane tamamen temizlendi.');
    } catch (e) {
      debugPrint('❌ Kütüphane temizleme hatası: $e');
      rethrow;
    }
  }

  // ==================== PRIVATE METODLAR ====================

  Future<String?> _getDownloadsPath() async {
    if (Platform.isAndroid) {
      final downloadsPath = '/storage/emulated/0/Download';
      if (await Directory(downloadsPath).exists()) {
        return downloadsPath;
      }
      final altPath = '/sdcard/Download';
      if (await Directory(altPath).exists()) {
        return altPath;
      }
    } else if (Platform.isIOS) {
      final appDir = await getApplicationDocumentsDirectory();
      return appDir.path;
    }
    return null;
  }

  Future<List<Book>> _scanDirectory(Directory dir) async {
    List<Book> books = [];
    try {
      final List<FileSystemEntity> entities = await dir.list().toList();
      for (var entity in entities) {
        if (entity is File) {
          final extension = entity.path.split('.').last.toLowerCase();
          if (supportedExtensions.contains(extension)) {
            final book = await _processFile(entity);
            if (book != null) books.add(book);
          }
        } else if (entity is Directory) {
          final dirName = entity.path.split('/').last;
          if (dirName == 'data' || dirName == 'obb') {
            continue;
          }
          try {
            final subBooks = await _scanDirectory(entity);
            books.addAll(subBooks);
          } catch (e) {}
        }
      }
    } catch (e) {}
    return books;
  }

  Future<Book?> _processFile(File file) async {
    try {
      final existing = await _db.getBookByPath(file.path);
      if (existing != null) {
        final lastModified = await file.lastModified();
        if (!lastModified.isAfter(existing.lastOpened)) {
          return existing;
        }
      }

      final extension = file.path.split('.').last.toLowerCase();
      String title = file.path.split('/').last;
      String? author;
      String? coverPath;
      int pageCount = 0;

      switch (extension) {
        case 'epub':
          final data = await _processEpub(file);
          title = data['title'] ?? title;
          author = data['author'];
          coverPath = data['coverPath'];
          pageCount = data['pageCount'] ?? 0;
          break;
        case 'pdf':
          final data = await _processPdf(file);
          title = data['title'] ?? title;
          coverPath = data['coverPath'];
          pageCount = data['pageCount'] ?? 0;
          break;
        case 'docx':
        case 'doc':
        case 'pptx':
        case 'ppt':
        case 'xlsx':
        case 'xls':
          title = file.path.split('/').last;
          break;
      }

      String category = _extractCategory(file.path);

      final book = Book(
        id: _uuid.v4(),
        title: title,
        filePath: file.path,
        fileType: extension,
        author: author,
        coverPath: coverPath,
        category: category,
        pageCount: pageCount,
        currentPage: 0,
        lastOpened: DateTime.now(),
        dateAdded: DateTime.now(),
      );
      await _db.insertBook(book);
      debugPrint('✅ Dosya eklendi: $title ($extension)');
      return book;
    } catch (e) {
      debugPrint('❌ Dosya işleme hatası: ${file.path} - $e');
      return null;
    }
  }

  // ==================== EPUB İŞLEME ====================
  Future<Map<String, dynamic>> _processEpub(File file) async {
    final Map<String, dynamic> result = {};
    try {
      final bytes = await file.readAsBytes();
      final epubBook = await EpubReader.readBook(bytes);
      result['title'] = epubBook.title ?? file.path.split('/').last;
      result['author'] = epubBook.author;
      result['pageCount'] = epubBook.chapters.length;
      result['coverPath'] = null;
      debugPrint('📖 EPUB işlendi: ${result['title']}');
    } catch (e, stack) {
      debugPrint('❌ EPUB işleme hatası: $e');
      debugPrint('Stack: $stack');
    }
    return result;
  }

  // ==================== PDF İŞLEME ====================
  Future<Map<String, dynamic>> _processPdf(File file) async {
    final Map<String, dynamic> result = {};
    try {
      final document = await PdfDocument.openFile(file.path);

      result['title'] = file.path.split('/').last;
      result['pageCount'] = document.pagesCount;

      if (document.pagesCount > 0) {
        final page = await document.getPage(1);
        final image = await page.render(
          width: 300,
          height: 400,
        );

        if (image != null) {
          final thumbnailBytes = image.bytes;
          if (thumbnailBytes != null && thumbnailBytes.isNotEmpty) {
            final path = await _saveCoverImage(thumbnailBytes, file.path);
            result['coverPath'] = path;
            debugPrint('📄 PDF kapak çıkarıldı (pdfx): ${result['title']}');
          } else {
            debugPrint('⚠️ PDF kapak bytes null: ${result['title']}');
            result['coverPath'] = null;
          }
        } else {
          debugPrint('⚠️ PDF kapak render null: ${result['title']}');
          result['coverPath'] = null;
        }

        await page.close();
        await document.close();
      } else {
        await document.close();
        debugPrint('⚠️ PDF boş: ${result['title']}');
        result['coverPath'] = null;
      }
    } catch (e) {
      debugPrint('❌ pdfx PDF işleme hatası: ${file.path} - $e');
      result['coverPath'] = null;
    }
    return result;
  }

  // ==================== KAPAK GÖRSELİNİ KAYDET ====================
  Future<String?> _saveCoverImage(Uint8List imageData, String filePath) async {
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final coversDir = Directory('${appDir.path}/covers');
      if (!await coversDir.exists()) {
        await coversDir.create(recursive: true);
      }
      final fileName = filePath.hashCode.toString();
      final coverPath = '${coversDir.path}/$fileName.png';
      await File(coverPath).writeAsBytes(imageData);
      return coverPath;
    } catch (e) {
      debugPrint('❌ Kapak kaydetme hatası: $e');
    }
    return null;
  }

  // ==================== YARDIMCI METOTLAR ====================
  String _extractCategory(String filePath) {
    final parts = filePath.split(Platform.pathSeparator);
    if (parts.length > 2) {
      return parts[parts.length - 2];
    }
    return 'Diğer';
  }

  Future<void> _cleanupDeletedBooks(List<String> existingPaths) async {
    final allBooks = await _db.getAllBooks();
    for (var book in allBooks) {
      if (!existingPaths.contains(book.filePath)) {
        if (book.coverPath != null) {
          final coverFile = File(book.coverPath!);
          if (await coverFile.exists()) {
            await coverFile.delete();
          }
        }
        await _db.deleteBook(book.id);
        debugPrint('🗑️ Silinen dosya temizlendi: ${book.title}');
      }
    }
  }
}