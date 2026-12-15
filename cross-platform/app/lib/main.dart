import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/services.dart';

import 'domain.dart';
import 'editor.dart';
import 'editing_viewport.dart';
import 'photo_list_navigation.dart';
import 'raw_develop.dart';
import 'library.dart';
import 'photos.dart';
import 'profile.dart';
import 'camera.dart';
import 'theme.dart';
import 'settings.dart';
import 'appearance.dart';
import 'community_activity.dart';
import 'app_stability.dart';
import 'album_batch.dart';
import 'app_launch_services.dart';
import 'app_open_files.dart';
import 'app_activation.dart';
import 'activation_page.dart';
import 'client_pick_guard.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  AppStability.install();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Roboto reference fonts',
    ], await rootBundle.loadString('assets/fonts/Roboto-APACHE-2.0.txt'));
  });
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  PaintingBinding.instance.imageCache.maximumSizeBytes = 32 << 20;
  final state = AppState(HueviaCore());
  runApp(HueviaApp(state: state, activation: AppActivation.production(state)));
  unawaited(state.initialize().then((_) => readAppearance(state.core.root)));
}

class HueviaApp extends StatefulWidget {
  const HueviaApp({super.key, required this.state, this.activation});
  final AppState state;
  final AppActivation? activation;
  @override
  State<HueviaApp> createState() => _HueviaAppState();
}

class _HueviaAppState extends State<HueviaApp> with WidgetsBindingObserver {
  static const usbAttachments = MethodChannel('cc.huevia/usb-attachment');
  final rootNavigatorKey = GlobalKey<NavigatorState>();
  late final _pickGuard = ClientPickGuard.of(widget.state);
  late final _usbInbox = GuardedUsbAttachments(_pickGuard);
  bool openingUsbAttachment = false;
  bool businessWasOpen = false;
  bool get businessAllowed => widget.activation?.allowsBusiness ?? true;
  AppOpenFiles? openFiles;
  late final launchServices = AppLaunchServices(
    state: widget.state,
    navigatorKey: rootNavigatorKey,
    canPrompt: () =>
        businessAllowed &&
        openFiles?.pending != true &&
        openFiles?.processing != true &&
        (!Platform.isAndroid || !_usbInbox.pending && !openingUsbAttachment) &&
        const [
          '/presets',
          '/photos',
          '/settings',
          '/profile',
        ].contains(router.routeInformationProvider.value.uri.path),
  );
  String? _activationRedirect(String path) {
    final activation = widget.activation;
    if (activation == null || !widget.state.ready) return null;
    if (!activation.allowsBusiness && path.startsWith('/photo/')) {
      return '/photos';
    }
    if (path == '/activation-details' &&
        activation.allowsBusiness &&
        !activation.enforced) {
      return '/settings';
    }
    return null;
  }

  late final GoRouter router = GoRouter(
    navigatorKey: rootNavigatorKey,
    redirect: (_, route) => _activationRedirect(route.uri.path),
    observers: [OpenFilesNavigationObserver(() => openFiles?.changed())],
    initialLocation: '/presets',
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigation) => HomeFrame(
          location: state.uri.path,
          navigation: navigation,
          child: navigation,
        ),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/presets',
                // The indexed shell retains its initial route across startup.
                // Refresh access in place without reparsing editor navigation.
                builder: (_, route) => ListenableBuilder(
                  listenable: widget.activation ?? widget.state,
                  builder: (_, _) => LibraryPage(
                    state: widget.state,
                    businessAllowed: businessAllowed,
                    openPresetId: route.uri.queryParameters['openPreset'] ?? '',
                    openRequest: route.uri.queryParameters['request'] ?? '',
                  ),
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/camera',
                builder: (_, _) => CameraPage(
                  state: widget.state,
                  businessAllowed: businessAllowed,
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/photos',
                builder: (_, _) => PhotosPage(
                  state: widget.state,
                  businessAllowed: businessAllowed,
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/settings',
                builder: (_, _) => SettingsPage(
                  state: widget.state,
                  activation: widget.activation,
                ),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/account',
        builder: (_, _) => AccountPage(state: widget.state),
      ),
      if (widget.activation case final activation?)
        GoRoute(
          path: '/activation-details',
          builder: (_, _) => ActivationPage(activation: activation),
        ),
      GoRoute(
        path: '/photo/:id',
        builder: (_, route) {
          final candidates = widget.state.photos.where(
            (photo) => photo.id == route.pathParameters['id'],
          );
          final photo = candidates.length == 1 ? candidates.first : null;
          final extra = route.extra;
          final list = extra is PhotoListLocation ? extra : null;
          final viewport = extra is EditingViewportState
              ? extra
              : list?.viewport;
          return photo == null
              ? const Scaffold(body: Center(child: Text('照片已不可用，请返回相册重新选择。')))
              : list != null
              ? PhotoListEditor(
                  key: ValueKey('list-${photo.id}'),
                  state: widget.state,
                  photo: photo,
                  location: list,
                )
              : photo.info['raw'] == true
              ? RawDevelopPage(
                  key: ValueKey('raw-${photo.id}'),
                  state: widget.state,
                  photo: photo,
                  automaticallyEdit: true,
                  viewportState: viewport,
                )
              : EditorPage(
                  key: ValueKey('edit-${photo.id}'),
                  state: widget.state,
                  photo: AiPhotoSource.albumEntry(photo, widget.state),
                  viewportState: viewport,
                );
        },
      ),
    ],
  );
  void routeChanged() {
    widget.state.cameraVisible.value =
        businessAllowed &&
        router.routeInformationProvider.value.uri.path == '/camera';
    openFiles?.changed();
  }

  void activationChanged() {
    final open = businessAllowed;
    if (businessWasOpen && !open) {
      final state = widget.state;
      state.cameraRecovery.forget();
      unawaited(_finishCameraWork(state));
    }
    businessWasOpen = open;
    // A router refresh re-parses history without the in-memory photo list
    // and viewport. Only navigate if access now requires a different page.
    // A pushed editor can sit above /photos without changing the base URI.
    final current = router.routerDelegate.currentConfiguration;
    if (current.isNotEmpty) {
      final redirect = _activationRedirect(current.last.matchedLocation);
      if (redirect != null) router.go(redirect);
    }
    routeChanged();
    if (open && Platform.isAndroid) openPendingUsbAttachment();
  }

  Future<void> _finishCameraWork(AppState state) async {
    try {
      await state.stopCameraLocation();
      if (state.cameraLiveActive) {
        final live = state.cameraLive;
        if (!await live.stopAfterCurrentFile(
          expectedOwner: live.owner,
          expectedProjectId: live.projectId,
        )) {
          await live.stop();
        }
      }
      // Existing downloads reach their current native/file transaction boundary.
      // The core permit prevents the next business action, while allowing its journal to flush.
    } catch (_) {
      // Keep the saved receipt for normal queue recovery after the next activation.
    }
  }

  bool get _usbReady {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return mounted &&
        businessAllowed &&
        widget.state.ready &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed);
  }

  void openPendingUsbAttachment() {
    if (!_usbReady ||
        _pickGuard.active ||
        !_usbInbox.pending ||
        openingUsbAttachment) {
      return;
    }
    openingUsbAttachment = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        final navigator = rootNavigatorKey.currentState;
        if (!mounted || navigator == null) return;
        await _usbInbox.openNext(
          ready: () => _usbReady && navigator.mounted,
          take: () => usbAttachments.invokeMapMethod<String, dynamic>('take'),
          show: (id, connect) async {
            widget.state.cameraVisible.value = false;
            await navigator.push<bool>(
              MaterialPageRoute<bool>(
                builder: (_) => CameraPage(
                  state: widget.state,
                  configuration: true,
                  attachedUsbId: id,
                  connectOnAttachment: connect,
                ),
              ),
            );
          },
        );
      } on MissingPluginException {
        // Opening the main app does not require the optional Android channel.
      } on PlatformException {
        // The USB device may have disappeared before its launch was handled.
      } finally {
        openingUsbAttachment = false;
        if (mounted) {
          routeChanged();
          openPendingUsbAttachment();
        }
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final activation = widget.activation;
      if (activation != null) {
        unawaited(
          activation.resume().then<void>((_) async {
            if (mounted && businessAllowed) {
              await widget.state.cameraRecovery.resume();
            }
          }),
        );
      } else {
        unawaited(widget.state.cameraRecovery.resume());
      }
      if (Platform.isAndroid) openPendingUsbAttachment();
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      widget.state.cameraRecovery.backgrounded();
      widget.activation?.suspend();
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.activation case final activation?) {
      widget.state.core.activationPermit = activation.permits;
      activation.addListener(activationChanged);
      activation.attach();
    }
    router.routerDelegate.addListener(routeChanged);
    routeChanged();
    if (Platform.isAndroid || Platform.isIOS) {
      openFiles = AppOpenFiles(
        state: widget.state,
        canOpen: () =>
            mounted &&
            businessAllowed &&
            !_pickGuard.active &&
            rootNavigatorKey.currentState != null &&
            !rootNavigatorKey.currentState!.canPop() &&
            !openingUsbAttachment &&
            const [
              '/presets',
              '/photos',
              '/camera',
              '/settings',
              '/profile',
            ].contains(router.routeInformationProvider.value.uri.path),
        openPhoto: (photo) =>
            unawaited(router.push<void>('/photo/${photo.id}')),
        openPreset: (preset, request) => router.go(
          Uri(
            path: '/presets',
            queryParameters: {'openPreset': preset.id, 'request': request},
          ).toString(),
        ),
        message: (text) {
          final context = rootNavigatorKey.currentContext;
          if (context != null) {
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              SnackBar(
                content: Text(text),
                duration: const Duration(seconds: 4),
              ),
            );
          }
        },
      )..attach();
    }
    launchServices.attach();
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isAndroid) {
      usbAttachments.setMethodCallHandler((call) async {
        if (call.method == 'attachmentAvailable') {
          _usbInbox.available();
          openPendingUsbAttachment();
        }
      });
      _pickGuard.addListener(openPendingUsbAttachment);
      widget.state.addListener(openPendingUsbAttachment);
      openPendingUsbAttachment();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid) {
      _pickGuard.removeListener(openPendingUsbAttachment);
      widget.state.removeListener(openPendingUsbAttachment);
      usbAttachments.setMethodCallHandler(null);
    }
    launchServices.dispose();
    openFiles?.dispose();
    router.routerDelegate.removeListener(routeChanged);
    router.dispose();
    if (widget.activation case final activation?) {
      activation.removeListener(activationChanged);
      activation.dispose();
      widget.state.core.activationPermit = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.state,
      appearanceMode,
      widget.activation,
    ]),
    builder: (context, _) => MaterialApp.router(
      title: 'Huevia',
      debugShowCheckedModeBanner: false,
      theme: hueviaTheme(Brightness.light),
      darkTheme: hueviaTheme(Brightness.dark),
      themeMode: appearanceMode.value,
      routerConfig: router,
      builder: (context, child) {
        if (widget.state.ready) {
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: Theme.of(context).appBarTheme.systemOverlayStyle!,
            child: CommunityActivity(
              state: widget.state,
              enabled: businessAllowed,
              child: child!,
            ),
          );
        }
        return Scaffold(
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'Huevia',
                        style: TextStyle(
                          fontSize: 32,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 24),
                      if (widget.state.failure == null) ...[
                        const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        const Text('正在打开照片与预设库'),
                      ] else ...[
                        Text(widget.state.failure!),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: widget.state.initialize,
                          child: const Text('重新打开'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

class HomeFrame extends StatefulWidget {
  const HomeFrame({
    super.key,
    required this.location,
    required this.child,
    this.navigation,
  });
  final String location;
  final Widget child;
  final StatefulNavigationShell? navigation;
  static const paths = ['/presets', '/camera', '/photos', '/settings'];
  @override
  State<HomeFrame> createState() => _HomeFrameState();
}

class _HomeFrameState extends State<HomeFrame> {
  String get location => widget.location;
  Widget get child => widget.child;
  StatefulNavigationShell? get navigation => widget.navigation;
  static const paths = HomeFrame.paths;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: NotificationListener<AlbumSelectionChanged>(
      onNotification: (_) => true,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, bounds) {
            final rail = bounds.maxWidth >= 600;
            final scale = MediaQuery.textScalerOf(context).scale(1);
            final p = HuePalette.of(context);
            final density = MediaQuery.devicePixelRatioOf(context);
            double snap(double value) => (value * density).round() / density;
            final height = snap(
              65.0 + ((scale - 1.2).clamp(0, double.infinity) * 24).round(),
            );
            final width = snap((bounds.maxWidth - 48).clamp(0.0, 360.0));
            final innerPixels = ((width - 2 * snap(4)) * density).round();
            final navigation = Padding(
              padding: EdgeInsets.symmetric(
                horizontal: rail ? 8 : snap(4),
                vertical: rail ? 6 : snap(4),
              ),
              child: Flex(
                direction: rail ? Axis.vertical : Axis.horizontal,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < paths.length; i++)
                    if (rail)
                      _destination(context, i, true)
                    else
                      SizedBox(
                        width:
                            ((innerPixels * (i + 1) / 4).floor() -
                                (innerPixels * i / 4).floor()) /
                            density,
                        child: _destination(context, i, false),
                      ),
                ],
              ),
            );
            return Stack(
              children: [
                Positioned.fill(
                  left: rail ? 80 : 0,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: child,
                    ),
                  ),
                ),
                if (rail)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: 80,
                    child: ColoredBox(color: p.glass, child: navigation),
                  )
                else if (!rail)
                  Positioned(
                    left:
                        ((bounds.maxWidth - width) * density / 2).floor() /
                        density,
                    bottom: snap(14),
                    child: SizedBox(
                      width: width,
                      height: height,
                      child: HueGlass(child: navigation),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );

  Widget _destination(BuildContext context, int index, bool rail) {
    final selected = paths.indexOf(location) == index;
    final p = HuePalette.of(context);
    final label = ['预设', '同步', '相册', '设置'][index];
    void select() {
      if (navigation != null) {
        navigation!.goBranch(index);
      } else {
        context.go(paths[index]);
      }
    }

    final item = Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      onTap: select,
      child: Material(
        color: selected && !rail ? p.primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(40),
        child: InkWell(
          borderRadius: BorderRadius.circular(40),
          onTap: select,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 54,
                  height: 26,
                  decoration: rail && selected
                      ? BoxDecoration(
                          color: p.primaryContainer,
                          borderRadius: BorderRadius.circular(16),
                        )
                      : null,
                  child: Center(
                    child: SizedBox(
                      width: 26,
                      height: 26,
                      child: Stack(
                        alignment: Alignment.center,
                        clipBehavior: Clip.none,
                        children: [
                          HueIcon(
                            [
                              HueIconKind.presets,
                              HueIconKind.camera,
                              HueIconKind.album,
                              HueIconKind.settings,
                            ][index],
                            size: 23,
                            color: selected
                                ? p.onPrimaryContainer
                                : p.secondary,
                          ),
                          if (index == 3 &&
                              CommunityActivity.unreadOf(context) > 0)
                            Positioned(
                              top: 0,
                              right: 0,
                              child: ExcludeSemantics(
                                child: Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: Theme.of(context).colorScheme.error,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.2,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                    color: selected
                        ? (rail ? p.ink : p.onPrimaryContainer)
                        : p.secondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return rail ? SizedBox(height: 72, child: item) : item;
  }
}
