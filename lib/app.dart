import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'features/menu/presentation/bloc/menu_bloc.dart';
import 'features/table/presentation/bloc/table_bloc.dart';
import 'features/orders/presentation/bloc/cart_bloc.dart';
import 'features/auth/presentation/bloc/auth_bloc.dart';
import 'core/widgets/connection_banner.dart';
import 'core/config/brand_config.dart';
import 'core/di/injection_container.dart' as di;
import 'core/services/reload_signal_service.dart';

class MyApp extends StatefulWidget {
  final GoRouter router;

  const MyApp({super.key, required this.router});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  late final MenuBloc _menuBloc = di.sl<MenuBloc>()..add(LoadMenu());
  StreamSubscription<void>? _reloadSub;

  @override
  void initState() {
    super.initState();
    // Always-on listener so a staff "Reload all" signal reaches this client
    // instantly. Web reloads the page; native (Android kiosk) re-fetches the
    // masterfile from the consolidator in place.
    final reloadSignal = di.sl<ReloadSignalService>()..start();
    _reloadSub = reloadSignal.signals.listen((_) => _menuBloc.add(LoadMenu()));
  }

  @override
  void dispose() {
    _reloadSub?.cancel();
    _menuBloc.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocProvider(
      providers: [
        BlocProvider<MenuBloc>.value(value: _menuBloc),
        BlocProvider<TableBloc>(create: (context) => di.sl<TableBloc>()),
        BlocProvider<CartBloc>(create: (context) => di.sl<CartBloc>()),
        BlocProvider<AuthBloc>(
          create: (context) => di.sl<AuthBloc>()..add(const AuthCheckSession()),
        ),
      ],
      // The HTML loading splash (web/index.html) is dismissed by each cold-entry
      // page via SplashDismisser, once that page's background image has decoded,
      // so there is no blank gap between the splash and the first painted frame.
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        title: BrandConfig.current.displayName,
        routerConfig: widget.router,
        builder: (context, child) => ConnectionBanner(child: child ?? const SizedBox.shrink()),
        theme: ThemeData(
          // Dark default so the brief gap between the HTML splash and the first
          // painted page (background images / bloc data still loading) is
          // seamless with the splash instead of flashing white.
          scaffoldBackgroundColor: const Color(0xFF121212),
          fontFamily: 'Roboto',
        ),
      ),
    );
  }
}
