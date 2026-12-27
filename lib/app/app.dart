import 'dart:io';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flex_color_scheme/flex_color_scheme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pyrite_ide/app/routes.dart';
import 'package:pyrite_ide/core/constants/basic.dart';
import 'package:pyrite_ide/core/constants/corner_radius.dart';
import 'package:pyrite_ide/core/constants/selection.dart';
import 'package:pyrite_ide/core/constants/theme_density.dart';
import 'package:pyrite_ide/core/sdk/environment_broadcaster.dart';
import 'package:pyrite_ide/core/sdk/models/plugin_theme.dart';
import 'package:pyrite_ide/core/services/app.dart';
import 'package:pyrite_ide/core/services/data_registry.dart';
import 'package:pyrite_ide/core/services/message/ide_message.dart';
import 'package:pyrite_ide/core/services/project/project_provider.dart';
import 'package:pyrite_ide/core/services/serial/serial_provider.dart';
import 'package:pyrite_ide/features/macos_menu.dart';
import 'package:responsive_framework/responsive_framework.dart';

class PyriteIDE extends ConsumerWidget {
  const PyriteIDE({super.key});

  /// Builds the Material sub-theme radii for [style].
  ///
  /// Every entry is the *outer* radius, so all top-level rounded surfaces share
  /// one value. Surfaces nested inside another rounded surface use
  /// [AppCornerRadii.inner] instead, which is `outer - gap`; see
  /// [AppCornerRadii]. Full-round shapes (pills, avatars, dots) keep their own
  /// radius and are not part of the nesting scale.
  FlexSubThemesData _subThemes(ThemeStyle style) {
    final AppCornerRadii corners = AppCornerRadii.forStyle(style);
    final double outer = corners.outer;
    // Every value here is the shared outer radius, so panels, cards, dialogs,
    // menus, fields and buttons all agree on one corner shape.
    return FlexSubThemesData(
      defaultRadius: outer,
      inputDecoratorRadius: outer,
      cardRadius: outer,
      chipRadius: outer,
      textButtonRadius: outer,
      elevatedButtonRadius: outer,
      outlinedButtonRadius: outer,
      filledButtonRadius: outer,
      segmentedButtonRadius: outer,
      toggleButtonsRadius: outer,
      popupMenuRadius: outer,
      menuRadius: outer,
      menuBarRadius: outer,
      menuIndicatorRadius: outer,
      searchBarRadius: outer,
      searchViewRadius: outer,
      fabRadius: outer,
      dialogRadius: outer,
      datePickerDialogRadius: outer,
      timePickerDialogRadius: outer,
      timePickerElementRadius: outer,
      snackBarRadius: outer,
      drawerRadius: outer,
      drawerIndicatorRadius: outer,
      bottomSheetRadius: outer,
      tooltipRadius: outer,
      navigationBarIndicatorRadius: outer,
      navigationRailIndicatorRadius: outer,
      // `compact` is the only tier that changes non-radius behavior.
      useM2StyleDividerInM3: style == ThemeStyle.compact,
      blendOnLevel: style == ThemeStyle.compact ? 20 : 10,
      blendOnColors: style != ThemeStyle.compact,
      inputDecoratorBorderType: FlexInputBorderType.outline,
      cardBorderWidth: style == ThemeStyle.compact ? 1 : null,
      cardElevation: style == ThemeStyle.compact ? 0 : null,
    );
  }

  ColorScheme _resolveColorScheme({
    required ColorScheme? dynamicScheme,
    required Color? seedColor,
    required Brightness brightness,
  }) {
    if (seedColor != null) {
      return ColorScheme.fromSeed(seedColor: seedColor, brightness: brightness);
    }
    if (dynamicScheme != null) return dynamicScheme;
    return ColorScheme.fromSeed(
      seedColor: Colors.deepOrange,
      brightness: brightness,
    );
  }

  ThemeData _buildTheme({
    required ColorScheme? dynamicScheme,
    required Color? seedColor,
    required Brightness brightness,
    required ThemeStyle style,
    PluginThemeData? pluginTheme,
  }) {
    final tokens = ThemeDensityTokens.forStyle(style);
    ThemeData baseTheme;
    if (pluginTheme != null) {
      baseTheme = pluginTheme.toThemeData(brightness: brightness);
    } else {
      final scheme = _resolveColorScheme(
        dynamicScheme: dynamicScheme,
        seedColor: seedColor,
        brightness: brightness,
      );

      if (Platform.isAndroid) {
        final SystemUiOverlayStyle systemUiOverlayStyle = SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: scheme.surfaceContainer,
        );
        SystemChrome.setSystemUIOverlayStyle(systemUiOverlayStyle);
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
      baseTheme =
          FlexColorScheme(
            colorScheme: scheme,
            useMaterial3: true,
            fontFamily: "HarmonyOS Sans SC",
            visualDensity: tokens.visualDensity,
            subThemesData: _subThemes(style),
          ).toTheme.copyWith(
            scaffoldBackgroundColor: scheme.surface,
            appBarTheme: AppBarTheme(
              backgroundColor: scheme.surface,
              surfaceTintColor: Colors.transparent,
              foregroundColor: scheme.onSurface,
            ),
            navigationRailTheme: NavigationRailThemeData(
              backgroundColor: scheme.surfaceContainerLowest,
              indicatorColor: scheme.secondaryContainer,
              selectedIconTheme: IconThemeData(
                color: scheme.onSecondaryContainer,
              ),
              selectedLabelTextStyle: TextStyle(color: scheme.onSurface),
              unselectedIconTheme: IconThemeData(
                color: scheme.onSurfaceVariant,
              ),
              unselectedLabelTextStyle: TextStyle(
                color: scheme.onSurfaceVariant,
              ),
            ),
            navigationBarTheme: NavigationBarThemeData(
              backgroundColor: scheme.surfaceContainer,
              indicatorColor: scheme.secondaryContainer,
            ),
          );
    }

    // Resolved from the theme actually in use, so a plugin theme's scheme wins
    // over the built-in one for both tokens below.
    final scheme = baseTheme.colorScheme;
    return _applyDensityTokens(baseTheme, tokens).copyWith(
      // One text-selection tint for every editable and selectable surface.
      // `Theme` forwards this into `DefaultSelectionStyle`, which is what
      // `SelectionArea`, `SelectableText` and `EditableText` read when they are
      // given no explicit color of their own. Surfaces that paint themselves
      // (the editor, the terminal) take the same value from `AppSelection`.
      textSelectionTheme: TextSelectionThemeData(
        selectionColor: AppSelection.text(scheme),
      ),
      extensions: <ThemeExtension<dynamic>>[
        // Single source of truth for corner radii, shared by the built-in theme
        // and by plugin-provided themes.
        AppCornerRadii.forStyle(style),
      ],
    );
  }

  /// Applies the desktop density/typography overlay on top of any base theme
  /// (built-in or plugin-provided) so the selected style tier always wins.
  ThemeData _applyDensityTokens(ThemeData theme, ThemeDensityTokens tokens) {
    return theme.copyWith(
      visualDensity: tokens.visualDensity,
      materialTapTargetSize: tokens.materialTapTargetSize,
      textTheme: scaleTextTheme(theme.textTheme, tokens.fontSizeDelta),
      appBarTheme: theme.appBarTheme.copyWith(
        toolbarHeight: tokens.toolbarHeight,
      ),
      iconButtonTheme: _overlayIconButtonTheme(
        theme.iconButtonTheme,
        tokens.iconButtonTheme,
      ),
      buttonTheme: theme.buttonTheme.copyWith(
        minWidth: tokens.buttonMinimumSize.width,
        height: tokens.buttonMinimumSize.height,
        materialTapTargetSize: tokens.materialTapTargetSize,
      ),
      navigationRailTheme: _overlayNavRailTheme(
        theme.navigationRailTheme,
        tokens.navIconSize,
        tokens.navRailWidth,
      ),
      navigationDrawerTheme: _overlayNavDrawerTheme(
        theme.navigationDrawerTheme,
        tokens.navIconSize,
        tokens.drawerTileHeight,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: tokens.buttonMinimumSize,
          visualDensity: tokens.visualDensity,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: tokens.buttonMinimumSize,
          visualDensity: tokens.visualDensity,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: tokens.buttonMinimumSize,
          visualDensity: tokens.visualDensity,
        ),
      ),
      inputDecorationTheme: tokens.fontSizeDelta > 0
          ? theme.inputDecorationTheme.copyWith(isDense: true)
          : theme.inputDecorationTheme,
    );
  }

  /// Merges the tier [tokens] onto the base theme's icon button theme so that
  /// plugin/base colors and shapes are preserved while the tier's size,
  /// padding and tap target win.
  IconButtonThemeData? _overlayIconButtonTheme(
    IconButtonThemeData? base,
    IconButtonThemeData tokens,
  ) {
    if (base == null || base.style == null) return tokens;
    final b = base.style!;
    final t = tokens.style!;
    return IconButtonThemeData(
      style: ButtonStyle(
        animationDuration: t.animationDuration ?? b.animationDuration,
        visualDensity: t.visualDensity ?? b.visualDensity,
        foregroundColor: t.foregroundColor ?? b.foregroundColor,
        backgroundColor: t.backgroundColor ?? b.backgroundColor,
        overlayColor: t.overlayColor ?? b.overlayColor,
        shadowColor: t.shadowColor ?? b.shadowColor,
        surfaceTintColor: t.surfaceTintColor ?? b.surfaceTintColor,
        elevation: t.elevation ?? b.elevation,
        padding: t.padding ?? b.padding,
        minimumSize: t.minimumSize ?? b.minimumSize,
        fixedSize: t.fixedSize ?? b.fixedSize,
        maximumSize: t.maximumSize ?? b.maximumSize,
        iconSize: t.iconSize ?? b.iconSize,
        iconColor: t.iconColor ?? b.iconColor,
        side: t.side ?? b.side,
        shape: t.shape ?? b.shape,
        mouseCursor: t.mouseCursor ?? b.mouseCursor,
        tapTargetSize: t.tapTargetSize ?? b.tapTargetSize,
        textStyle: t.textStyle ?? b.textStyle,
        enableFeedback: t.enableFeedback ?? b.enableFeedback,
        alignment: t.alignment ?? b.alignment,
        splashFactory: t.splashFactory ?? b.splashFactory,
      ),
    );
  }

  /// Overlays the tier's [navIconSize]/[navRailWidth] onto the base navigation
  /// rail theme while keeping its colors.
  NavigationRailThemeData? _overlayNavRailTheme(
    NavigationRailThemeData? base,
    double navIconSize,
    double navRailWidth,
  ) {
    if (base == null) {
      return NavigationRailThemeData(
        minWidth: navRailWidth,
        useIndicator: false,
        selectedIconTheme: IconThemeData(size: navIconSize),
        unselectedIconTheme: IconThemeData(size: navIconSize),
      );
    }
    return NavigationRailThemeData(
      backgroundColor: base.backgroundColor,
      elevation: base.elevation,
      selectedLabelTextStyle: base.selectedLabelTextStyle,
      unselectedLabelTextStyle: base.unselectedLabelTextStyle,
      selectedIconTheme: IconThemeData(
        size: navIconSize,
        color: base.selectedIconTheme?.color,
      ),
      unselectedIconTheme: IconThemeData(
        size: navIconSize,
        color: base.unselectedIconTheme?.color,
      ),
      groupAlignment: base.groupAlignment,
      minWidth: base.minWidth ?? navRailWidth,
      useIndicator: false,
      minExtendedWidth: base.minExtendedWidth,
      labelType: base.labelType,
      indicatorColor: base.indicatorColor,
      indicatorShape: base.indicatorShape,
    );
  }

  /// Overlays the tier's [navIconSize]/[drawerTileHeight] onto the navigation
  /// drawer theme while keeping its colors.
  NavigationDrawerThemeData? _overlayNavDrawerTheme(
    NavigationDrawerThemeData? base,
    double navIconSize,
    double drawerTileHeight,
  ) {
    if (base == null) {
      return NavigationDrawerThemeData(
        tileHeight: drawerTileHeight,
        iconTheme: WidgetStatePropertyAll<IconThemeData?>(
          IconThemeData(size: navIconSize),
        ),
      );
    }
    return base.copyWith(
      tileHeight: drawerTileHeight,
      iconTheme: WidgetStatePropertyAll<IconThemeData?>(
        IconThemeData(size: navIconSize),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(projectIssueNotificationsProvider);
    ref.read(serialProvider.notifier).registerUpdateTask();

    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        final seedColor = ref.watch(themeColor);
        final style = ref.watch(themeStyle);
        final activePluginThemeIdValue = ref.watch(activePluginThemeId);
        // Registering an unselected plugin theme must not rebuild the app
        // shell: desktop terminal sessions remain attached to that shell.
        final pluginTheme = ref.watch(
          dataRegistryProvider.select(
            (registry) => activePluginThemeIdValue == null
                ? null
                : registry.getThemeById(activePluginThemeIdValue),
          ),
        );

        // Determine effective theme mode (plugin may force it)
        ThemeMode effectiveThemeMode = ref.watch(themeMode);
        if (pluginTheme?.mode == 'dark') {
          effectiveThemeMode = ThemeMode.dark;
        } else if (pluginTheme?.mode == 'light') {
          effectiveThemeMode = ThemeMode.light;
        }

        final app = MaterialApp.router(
          debugShowCheckedModeBanner: false,
          title: appName,
          themeMode: effectiveThemeMode,
          theme: _buildTheme(
            dynamicScheme: lightDynamic,
            seedColor: seedColor,
            brightness: Brightness.light,
            style: style,
            pluginTheme: pluginTheme,
          ),
          darkTheme: _buildTheme(
            dynamicScheme: darkDynamic,
            seedColor: seedColor,
            brightness: Brightness.dark,
            style: style,
            pluginTheme: pluginTheme,
          ),
          routerConfig: routes,
          builder: (context, child) {
            setAppContext(context);
            return Material(
              child: Stack(
                children: [
                  ResponsiveBreakpoints.builder(
                    // Inside the responsive scope so it can read the
                    // breakpoints that define the plugin-facing layout mode.
                    child: EnvironmentBroadcaster(child: child!),
                    breakpoints: [
                      const Breakpoint(start: 0, end: 599, name: MOBILE),
                      const Breakpoint(start: 600, end: 839, name: TABLET),
                      const Breakpoint(
                        start: 840,
                        end: double.infinity,
                        name: DESKTOP,
                      ),
                    ],
                  ),
                  const IdeMessageHost(),
                ],
              ),
            );
          },
        );

        // The platform-provided menu items exist only where the target
        // platform is macOS; a macOS host running another target -- the test
        // environment -- has none of them.
        if (defaultTargetPlatform == TargetPlatform.macOS) {
          return MacOSMenu(app: app);
        }
        return app;
      },
    );
  }
}
