import 'package:get_it/get_it.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/device_id_service.dart';
import '../services/reload_signal_service.dart';
import '../services/order_filter_config_service.dart';
import '../services/billed_order_config_service.dart';
import '../services/service_charge_config_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../config/app_config.dart';
import '../config/app_variant.dart';
import '../../features/menu/data/datasources/menu_data_source.dart';
import '../../features/menu/data/datasources/menu_online_datasource.dart';
import '../../features/menu/data/datasources/menu_local_datasource.dart';
import '../../features/menu/presentation/bloc/menu_bloc.dart';
import '../../features/menu_admin/presentation/bloc/menu_admin_bloc.dart';
import '../../features/clear_orders/presentation/bloc/clear_orders_bloc.dart';
import '../../features/orders/data/datasources/orders_data_source.dart';
import '../../features/orders/data/datasources/orders_online_datasource.dart';
import '../../features/orders/data/datasources/orders_local_datasource.dart';
import '../../features/table/data/datasources/table_data_source.dart';
import '../../features/table/data/datasources/table_online_datasource.dart';
import '../../features/table/data/datasources/table_local_datasource.dart';
import '../../features/table/presentation/bloc/table_bloc.dart';
import '../../features/orders/presentation/bloc/cart_bloc.dart';
import '../../features/auth/data/auth_session_store.dart';
import '../../features/auth/data/datasources/user_data_source.dart';
import '../../features/auth/data/datasources/local_user_data_source.dart';
import '../../features/auth/data/datasources/online_user_data_source.dart';
import '../../features/auth/presentation/bloc/auth_bloc.dart';
import '../../features/table_qr/data/table_qr_session.dart';
import '../../features/kiosk/data/kiosk_settings_repository.dart';

final sl = GetIt.instance;

Future<void> init() async {
  // External
  final sharedPreferences = await SharedPreferences.getInstance();
  await _resetSessionsOnClientChange(sharedPreferences);
  sl.registerLazySingleton(() => sharedPreferences);
  sl.registerLazySingleton(() => Supabase.instance.client);

  // Core
  sl.registerLazySingleton(() => DeviceIdService(sl()));
  sl.registerLazySingleton(() => ReloadSignalService(sl()));
  sl.registerLazySingleton(() => OrderFilterConfigService(sl()));
  sl.registerLazySingleton(() => BilledOrderConfigService(sl()));
  sl.registerLazySingleton(() => ServiceChargeConfigService(sl()));
  sl.registerLazySingleton(() => TableQrSession(sl(), sl()));
  sl.registerLazySingleton(() => KioskSettingsRepository(sl()));
  // Features - Home
  sl.registerLazySingleton(() => MenuBloc(sl(), kioskSettings: AppVariant.current == AppVariant.kiosk ? sl() : null));

  // Use cases

  // Repository

  // Data sources — implementation selected by the active app mode.
  sl.registerLazySingleton<MenuDataSource>(
    () => AppConfig.isLocal ? LocalMenuDataSource(sl()) : OnlineMenuDataSource(sl()),
  );
  sl.registerLazySingleton<OrdersDataSource>(
    () => AppConfig.isLocal ? LocalOrdersDataSource(sl(), sl()) : OnlineOrdersDataSource(sl()),
  );
  sl.registerLazySingleton<TableDataSource>(
    () => AppConfig.isLocal ? LocalTableDataSource(sl()) : OnlineTableDataSource(sl()),
  );
  sl.registerLazySingleton<UserDataSource>(
    () => AppConfig.isLocal ? LocalUserDataSource(sl()) : OnlineUserDataSource(),
  );

  // Auth session persistence (survives browser refresh)
  sl.registerLazySingleton(() => AuthSessionStore(sl()));

  // Bloct
  sl.registerFactory(() => TableBloc(sl()));
  sl.registerFactory(() => MenuAdminBloc(sl()));
  sl.registerFactory(() => ClearOrdersBloc(sl(), sl()));
  sl.registerFactory(() => CartBloc(sl(), sl(), sl(), sl(), sl(), sl(), sl()));
  sl.registerLazySingleton(() => AuthBloc(sl(), sl()));

  // Core

  // External is registered at the top
}

/// Every store serves this app from the same LAN IP, so all stores share one
/// browser origin (and one localStorage). When the build's CLIENT_ID differs
/// from the one last seen, drop the previous store's sessions so a waiter
/// login or table session never leaks across stores. Device id is kept.
Future<void> _resetSessionsOnClientChange(SharedPreferences prefs) async {
  final clientId = AppConfig.clientId;
  if (clientId.isEmpty) return;
  const key = 'app_client_id';
  if (prefs.getString(key) == clientId) return;
  await prefs.remove('waiter_session');
  await prefs.remove('table_qr_session');
  await prefs.setString(key, clientId);
}
