import "package:android_background_clipboard/android_background_clipboard.dart";
import "package:android_id/android_id.dart";
import "package:clipboard/base/constants/strings/strings.dart";
import "package:clipboard/base/data/isar/isar_database.dart";
import "package:clipboard/base/data/isar/isar_database_service.dart";
import "package:clipboard/base/data/services/supabase_http_client.dart";
import "package:clipboard/base/data/services/supabase_session_reader.dart";
import "package:clipboard/base/domain/services/database_service.dart";
import 'package:device_info_plus/device_info_plus.dart';
import "package:flutter/foundation.dart";
import "package:flutter/services.dart";
import "package:focus_window/focus_window.dart";
import "package:injectable/injectable.dart";
import "package:isar_community/isar.dart";
import "package:package_info_plus/package_info_plus.dart";
import 'package:path/path.dart' as p;
import "package:path_provider/path_provider.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:supabase_flutter/supabase_flutter.dart";
import "package:tiny_storage/tiny_storage.dart";
import "package:universal_io/io.dart";
import "package:uuid/uuid.dart";

@module
abstract class RegisterModule {
  @preResolve
  Future<PackageInfo> get packageInfo async => await PackageInfo.fromPlatform();

  @singleton
  FocusWindow get focusWindow => FocusWindow();

  @Named("supabase_url")
  String get supabaseUrl => const String.fromEnvironment("SUPABASE_URL");

  @Named("supabase_key")
  String get supabaseKey => const String.fromEnvironment("SUPABASE_KEY");

  @Named("supabase_project_key")
  String get supabaseProjectKey => const String.fromEnvironment("PROJECT_KEY");

  @preResolve
  @singleton
  Future<SharedPreferences> get sharedPreferences =>
      SharedPreferences.getInstance();

  @singleton
  SupabaseHttpClient supabaseHttpClient(
    SharedPreferences preferences,
    @Named("supabase_project_key") String projectKey,
  ) => SupabaseHttpClient(
    // The Android background service rotates the session natively.
    sessionReader: Platform.isAndroid
        ? SupabaseSessionReader(preferences, projectKey)
        : null,
  );

  @preResolve
  @singleton
  Future<SupabaseClient> client(
    @Named("supabase_url") String url,
    @Named("supabase_key") String key,
    SupabaseHttpClient httpClient,
  ) async {
    final packageInfo = await PackageInfo.fromPlatform();
    final userAgent =
        "CopyCat/${packageInfo.version}+${packageInfo.buildNumber} "
        "(${Platform.operatingSystem}; ${Platform.operatingSystemVersion}; "
        "${Platform.localeName}; Installer: "
        "${packageInfo.installerStore ?? 'Unknown Store'})";

    await Supabase.initialize(
      url: url,
      publishableKey: key,
      debug: kDebugMode,
      headers: {"user-agent": userAgent},
      httpClient: httpClient,
      postgrestOptions: const PostgrestClientOptions(
        requestTimeout: Duration(seconds: 30),
      ),
    );
    return Supabase.instance.client;
  }

  @preResolve
  @singleton
  Future<TinyStorage> localCache() async {
    final appDir = await getApplicationDocumentsDirectory();
    final cacheDir = p.join(appDir.path, "cache");
    final storage = await TinyStorage.init("local_cache.json", path: cacheDir);
    return storage;
  }

  @preResolve
  @LazySingleton(dispose: closeIsarDb)
  Future<Isar> get db async {
    String? dbPath = Platform.environment[dbPathEnvKey];
    dbPath = dbPath ?? (await getApplicationDocumentsDirectory()).path;
    await openIsarDatabase(dbPath, dbName);
    return Isar.getInstance(dbName)!;
  }

  @LazySingleton()
  DatabaseService databaseService(Isar db) => IsarDatabaseService(db);

  @preResolve
  @Named("device_id")
  Future<String> deviceId(TinyStorage cache) async {
    const deviceIdKey = r"$$DEVICE_ID_KEY$$";

    final cachedDeviceId = cache.get<String?>(deviceIdKey);
    if (cachedDeviceId != null && cachedDeviceId.isNotEmpty) {
      return cachedDeviceId;
    }

    final deviceInfo = DeviceInfoPlugin();

    String? platformDeviceId;

    if (Platform.isAndroid) {
      // ANDROID_ID (SSAID): unique per device + signing key, survives
      // reinstalls. device_info_plus does not expose it; its `id` field is
      // Build.ID, which is shared by all devices on the same firmware build.
      try {
        platformDeviceId = await const AndroidId().getId();
      } on MissingPluginException {
        debugPrint("Failed to get Android ID: MissingPluginException");
      } on PlatformException catch (e) {
        debugPrint("Failed to get Android ID: ${e.message}");
      }
    } else if (Platform.isIOS) {
      platformDeviceId = (await deviceInfo.iosInfo).identifierForVendor;
    } else if (Platform.isMacOS) {
      platformDeviceId = (await deviceInfo.macOsInfo).systemGUID;
    } else if (Platform.isWindows) {
      platformDeviceId = (await deviceInfo.windowsInfo).deviceId;
    } else if (Platform.isLinux) {
      platformDeviceId = (await deviceInfo.linuxInfo).machineId;
    }

    final deviceId_ = (platformDeviceId != null && platformDeviceId.isNotEmpty)
        ? platformDeviceId
        : const Uuid().v4();
    cache.set(deviceIdKey, deviceId_);

    return deviceId_;
  }

  @LazySingleton()
  AndroidBackgroundClipboard get bgService =>
      const AndroidBackgroundClipboard();
}

Future<void> closeIsarDb(Isar db) async {
  await db.close();
}
