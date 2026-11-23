/// Which app this build is: the guest QR web app, the self-order kiosk, or the
/// waiter app. Set once by the entrypoint (`main_kiosk.dart` / `main_waiter.dart`);
/// the guest web app (`main.dart`) keeps the default.
enum AppVariant {
  web,
  kiosk,
  waiter;

  static AppVariant current = AppVariant.web;

  /// Kiosk and waiter devices are set up and looked after by staff, so their
  /// error screens show staff troubleshooting steps and technical details.
  bool get isStaffDevice => this != AppVariant.web;
}
