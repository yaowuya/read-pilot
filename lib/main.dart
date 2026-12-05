import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sembast/sembast_memory.dart';

import 'app.dart';
import 'application/app_controller.dart';
import 'data/app_repository.dart';
import 'data/database.dart';
import 'services/source_engine.dart';
import 'ui/components/brand_mark.dart';
import 'ui/theme.dart';

void main() {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  // Web exposes the canvas controls through its semantics tree. Native
  // platforms request this themselves when an accessibility service is active.
  if (kIsWeb) binding.ensureSemantics();
  final initialRoute = binding.platformDispatcher.defaultRouteName;
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Noto Sans SC',
    ], await rootBundle.loadString('assets/fonts/OFL.txt'));
    yield LicenseEntryWithLineBreaks([
      'Noto Serif SC',
    ], await rootBundle.loadString('assets/fonts/OFL-NotoSerifSC.txt'));
  });
  launchReadPilot(initialRoute: initialRoute, openLibrary: _createController);
}

Future<AppController> _createController() async {
  final preview = await readShelfPreview();
  final opening = openAppDatabase();
  if (preview == null || preview.isEmpty) {
    return _openFreshLibrary(opening);
  }
  final memory = await databaseFactoryMemory.openDatabase('shelf-preview');
  final controller = AppController(AppRepository(memory), SourceEngine());
  controller.adoptShelfPreview(preview);
  unawaited(_openStoredLibrary(controller, opening));
  return controller;
}

Future<AppController> _openFreshLibrary(Future<Database> opening) async {
  final database = await opening;
  final controller = AppController(AppRepository(database), SourceEngine());
  try {
    // 书架数据返回后就进入应用。书源等其余数据由书架首帧之后再装。
    await controller.initializeShelf(deferLibraryChoice: true);
    await rememberShelfPreview(controller.books);
    return controller;
  } catch (_) {
    controller.dispose();
    await database.close();
    rethrow;
  }
}

Future<void> _openStoredLibrary(
  AppController controller,
  Future<Database> opening,
) async {
  try {
    final database = await opening;
    controller.repository.database = database;
    await controller.finishShelfPreview();
    await rememberShelfPreview(controller.books);
  } catch (error, stack) {
    controller.failShelfPreview(error, stack);
  }
}

/// Android's launch window and the Web host already draw the brand. Start the
/// real open immediately there; painting a second Flutter splash would also
/// request the CJK font and logo before any of its controls could be used.
void launchReadPilot({
  required String initialRoute,
  required Future<AppController> Function() openLibrary,
  bool? hostShowsLoading,
}) {
  final nativeLaunchWindow =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  // Android 的系统启动窗已经在显示。先画出不含内置中文字体的空白帧，
  // 让书库打开和首帧重叠；等数据就绪再换上书架。
  if (nativeLaunchWindow && hostShowsLoading != true) {
    runApp(
      _Startup(
        initialRoute: initialRoute,
        openLibrary: openLibrary,
        plain: true,
      ),
    );
    return;
  }
  if (!(hostShowsLoading ?? (kIsWeb || nativeLaunchWindow))) {
    runApp(_Startup(initialRoute: initialRoute, openLibrary: openLibrary));
    return;
  }
  Future<void> open() async {
    try {
      final controller = await openLibrary();
      runApp(ReadPilotApp(controller: controller, initialRoute: initialRoute));
    } catch (_) {
      runApp(_StartupError(onRetry: open));
    }
  }

  open();
}

class _Startup extends StatefulWidget {
  const _Startup({
    required this.initialRoute,
    required this.openLibrary,
    this.plain = false,
  });
  final String initialRoute;
  final Future<AppController> Function() openLibrary;

  /// Android 启动窗已经有品牌画面，这里不再画第二套启动文案，也不引用内置字体。
  final bool plain;

  @override
  State<_Startup> createState() => _StartupState();
}

class _StartupState extends State<_Startup> {
  AppController? _controller;
  bool _failed = false;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    // Platform storage yields to the event loop. Start it now, not after an
    // additional frame; the pending UI can paint independently.
    _open();
  }

  Future<void> _open() async {
    if (_opening) return;
    _opening = true;
    if (_failed) setState(() => _failed = false);
    try {
      final controller = await widget.openLibrary();
      if (mounted) setState(() => _controller = controller);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return _StartupError(onRetry: _open);
    final brightness = MediaQuery.platformBrightnessOf(context);
    final dark = brightness == Brightness.dark;
    final background = dark ? const Color(0xFF18191B) : Colors.white;
    final controller = _controller;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (controller == null) {
      if (widget.plain) {
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: appSystemBars(brightness),
          child: ColoredBox(color: background),
        );
      }
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: appSystemBars(brightness),
        child: ColoredBox(
          color: background,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: SafeArea(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const BrandMark(size: 64),
                    const SizedBox(height: 16),
                    Text(
                      '正在打开书架…',
                      style: TextStyle(
                        inherit: false,
                        fontSize: 14,
                        color: dark
                            ? const Color(0xFFB0B3B8)
                            : const Color(0xFF626976),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final app = ReadPilotApp(
      controller: controller,
      initialRoute: widget.initialRoute,
    );
    // Keep the navigator mounted and interactive throughout the transition.
    return ColoredBox(
      color: background,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: widget.plain || reduceMotion ? 1.0 : .45, end: 1),
        duration: widget.plain || reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        child: app,
        builder: (_, value, child) => Opacity(
          key: const Key('startup-entry-opacity'),
          opacity: reduceMotion ? 1 : value,
          child: child,
        ),
      ),
    );
  }
}

class _StartupError extends StatefulWidget {
  const _StartupError({required this.onRetry});
  final Future<void> Function() onRetry;
  @override
  State<_StartupError> createState() => _StartupErrorState();
}

class _StartupErrorState extends State<_StartupError> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    themeMode: ThemeMode.system,
    theme: appTheme(),
    darkTheme: appTheme(Brightness.dark),
    builder: (context, _) => AnnotatedRegion<SystemUiOverlayStyle>(
      value: appSystemBars(Theme.of(context).brightness),
      child: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const BrandMark(size: 48),
                const SizedBox(height: 24),
                const Text(
                  '阅读',
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 4,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  '暂时无法打开本地书库。请检查存储空间，\n或确认浏览器允许此站点存储数据。',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: context.appColors.muted, height: 1.8),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          if (_busy) return;
                          FocusScope.of(context).unfocus();
                          setState(() => _busy = true);
                          await widget.onRetry();
                          if (mounted) setState(() => _busy = false);
                        },
                  child: Text(_busy ? '正在重试…' : '重试'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
