import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/auth_image.dart';
import '../../../../shared/widgets/shared_widgets.dart';
import '../../data/employee_api.dart';
import '../controllers/dashboard_controller.dart';
import 'login_page.dart';
import 'my_profile_tabs.dart';
import 'notifications_page.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// MY PROFILE — the portal's pages/profile/MyProfilePage.jsx + EditProfilePage.jsx
//
//   GET   /api/v1/employees/me            — your own record (the JWT says whose)
//   PATCH /api/v1/employees/{employeeId}  — your own non-sensitive fields only:
//                                           { phone, currentAddress, bloodGroup }
//
// Your photo (tap for full size), your code, department, branch, designation and
// status, your email / mobile / joining date, and "Edit my details". A login
// with no employee record (Platform Admin, a standalone login with a pseudo id,
// or /me answering 404) sees only who it is — nothing to edit.
// ═══════════════════════════════════════════════════════════════════════════════

/// A standalone login's employee id is a pseudo id from this number up — it has
/// no employee record (the portal's PSEUDO_ID_BASE).
const int _pseudoIdBase = 1000000000000;

class MyProfileController extends GetxController {
  final _api = EmployeeApi();
  static const _storage = FlutterSecureStorage();

  final profile = Rxn<Map<String, dynamic>>();
  final loading = false.obs;
  final failed = false.obs;

  /// True when there is no employee record to show (the portal's AccountView).
  final showAccount = false.obs;

  int? _storedEmployeeId;

  /// Bumped after a new photo is uploaded, so every photo on screen reads it
  /// again (the server keeps the same address for the new photo).
  final photoVersion = 0.obs;
  final uploadingPhoto = false.obs;

  /// The portal's limit (and the server's): JPG or PNG, at most 5 MB.
  static const int _maxPhotoBytes = 5 * 1024 * 1024;

  @override
  void onInit() {
    super.onInit();
    load();
  }

  void _photoSnack(String title, String text, Color color) =>
      Get.snackbar(title, text,
          backgroundColor: color,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          margin: const EdgeInsets.all(16));

  /// Upload photo / Change photo — the portal's ProfilePhotoUploader:
  /// pick → check (JPG/PNG, ≤ 5 MB) → "Adjust your photo" (round crop, zoom
  /// 1–3×) → a 300×300 image → POST /api/v1/employees/{id}/photo at once.
  Future<void> changePhoto() async {
    if (uploadingPhoto.value) return;
    final id = employeeId;
    if (id == null) {
      _photoSnack(
          'Photo',
          'Cannot upload photo — employee record not loaded yet.',
          AppColors.danger);
      return;
    }

    final source = await Get.bottomSheet<ImageSource>(
      SafeArea(
        child: Container(
          decoration: BoxDecoration(
              color: ThemeController.to.surface,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(20))),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 8),
            ListTile(
              leading: const Icon(Icons.photo_camera_rounded),
              title: const Text('Take a photo'),
              onTap: () => Get.back(result: ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_rounded),
              title: const Text('Choose from gallery'),
              onTap: () => Get.back(result: ImageSource.gallery),
            ),
            const SizedBox(height: 8),
          ]),
        ),
      ),
    );
    if (source == null) return;

    XFile? shot;
    try {
      shot = await ImagePicker().pickImage(
        source: source,
        preferredCameraDevice: CameraDevice.front,
        maxWidth: 2048, // plenty for a 300×300 crop; keeps memory low
        maxHeight: 2048,
        imageQuality: 95,
      );
    } catch (_) {
      _photoSnack('Photo', 'The camera or gallery could not be opened.',
          AppColors.danger);
      return;
    }
    if (shot == null) return;

    final name = shot.name.toLowerCase();
    final mime = (shot.mimeType ?? '').toLowerCase();
    final okType = mime == 'image/jpeg' ||
        mime == 'image/png' ||
        name.endsWith('.jpg') ||
        name.endsWith('.jpeg') ||
        name.endsWith('.png');
    if (!okType) {
      _photoSnack(
          'Photo', 'Please choose a JPG or PNG image.', AppColors.danger);
      return;
    }
    final bytes = await shot.readAsBytes();
    if (!kIsWeb) {
      try {
        await File(shot.path).delete(); // the picker's temp copy
      } catch (_) {}
    }
    if (bytes.length > _maxPhotoBytes) {
      _photoSnack(
          'Photo',
          'Image is larger than 5 MB. Please choose a smaller file.',
          AppColors.danger);
      return;
    }

    ui.Image image;
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      image = (await codec.getNextFrame()).image;
    } catch (_) {
      _photoSnack('Photo', 'Could not crop the image.', AppColors.danger);
      return;
    }

    final cropped = await Get.to<Uint8List>(() => _PhotoCropPage(image: image),
        fullscreenDialog: true, transition: Transition.downToUp);
    image.dispose();
    if (cropped == null) return; // Cancel

    uploadingPhoto.value = true;
    try {
      await _api.uploadProfilePhotoBytes(id, cropped);
      final before = photoUrl;
      if (before != null) AuthImage.evict(before);
      await load();
      final after = photoUrl;
      if (after != null) AuthImage.evict(after);
      photoVersion.value++;
      _photoSnack('Photo', 'Profile photo updated.', AppColors.success);
    } on DioException catch (e) {
      final d = e.response?.data;
      final msg = d is Map ? d['message']?.toString() : null;
      _photoSnack(
          'Photo',
          (msg != null && msg.trim().isNotEmpty)
              ? msg
              : 'Could not save the photo.',
          AppColors.danger);
    } catch (_) {
      _photoSnack('Photo', 'Could not save the photo.', AppColors.danger);
    } finally {
      uploadingPhoto.value = false;
    }
  }

  /// A new sign-in: forget the last person's record, read this one's.
  /// (The controller is kept for the whole session so the app bar, the
  /// sidebar and the profile sheet can show your photo too.)
  Future<void> resetForNewSession() async {
    profile.value = null;
    showAccount.value = false;
    failed.value = false;
    _storedEmployeeId = null;
    await load();
  }

  /// The one shared instance — created (and kept) on first use.
  static MyProfileController get shared =>
      Get.isRegistered<MyProfileController>()
          ? Get.find<MyProfileController>()
          : Get.put(MyProfileController(), permanent: true);

  Future<void> load() async {
    loading.value = true;
    failed.value = false;
    try {
      _storedEmployeeId =
          int.tryParse(await _storage.read(key: 'employee_id') ?? '');
      final role = Get.isRegistered<AuthController>()
          ? AuthController.to.userRole.value
          : '';
      final id = _storedEmployeeId;
      final hasRecord =
          role != 'PLATFORM_ADMIN' && !(id != null && id >= _pseudoIdBase);
      if (!hasRecord) {
        showAccount.value = true;
        profile.value = null;
        return;
      }
      final data = await _api.getMyProfile();
      showAccount.value = false;
      profile.value = data.isEmpty ? null : data;
      if (data.isEmpty) failed.value = true;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        showAccount.value = true; // no employee record behind this login
        profile.value = null;
      } else {
        failed.value = true;
      }
    } catch (_) {
      failed.value = true;
    } finally {
      loading.value = false;
    }
  }

  /// The id PATCH goes to — the record's own id, else the one from sign-in.
  int? get employeeId {
    final p = profile.value;
    final v = p?['id'] ?? p?['employeeId'];
    final fromRecord = v is int ? v : int.tryParse(v?.toString() ?? '');
    return fromRecord ?? _storedEmployeeId;
  }

  String get fullName {
    final p = profile.value;
    final n = (p?['fullName'] ?? '').toString().trim();
    if (n.isNotEmpty) return n;
    final parts = '${p?['firstName'] ?? ''} ${p?['lastName'] ?? ''}'.trim();
    if (parts.isNotEmpty) return parts;
    return Get.isRegistered<AuthController>()
        ? AuthController.to.userName.value
        : '';
  }

  /// profilePhotoUrl (or profilePictureUrl) — null when there is none.
  String? get photoUrl {
    final p = profile.value;
    final u = (p?['profilePhotoUrl'] ?? p?['profilePictureUrl'])?.toString();
    return (u == null || u.trim().isEmpty) ? null : u.trim();
  }

  /// The system code, or "Assigned on approval" when none is issued yet.
  String get systemCode {
    final c = (profile.value?['employeeCode'] ?? '').toString().trim();
    return c.isEmpty ? 'Assigned on approval' : c;
  }

  /// "~" and the custom code, when one is set and differs from the system code.
  String? get customCodeNote {
    final custom = (profile.value?['customCode'] ?? '').toString().trim();
    if (custom.isEmpty) return null;
    final system = (profile.value?['employeeCode'] ?? '').toString().trim();
    return custom == system ? null : '~$custom';
  }

  /// PATCH your own details. Returns null on success, otherwise the field
  /// errors the server sent ({field: message}) or {'_': message}.
  Future<Map<String, String>?> saveDetails({
    required String phone,
    required String currentAddress,
    required String bloodGroup,
  }) async {
    final id = employeeId;
    if (id == null) {
      return {
        '_': 'Could not identify your employee record. Please sign in again.'
      };
    }
    try {
      await _api.patchEmployee(id, {
        'phone': phone.isEmpty ? null : phone,
        'currentAddress': currentAddress.isEmpty ? null : currentAddress,
        'bloodGroup': bloodGroup.isEmpty ? null : bloodGroup,
      });
      await load();
      return null;
    } on DioException catch (e) {
      final d = e.response?.data;
      final errors = d is Map ? d['errors'] : null;
      if (errors is Map && errors.isNotEmpty) {
        return errors.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
      final msg = d is Map ? d['message']?.toString() : null;
      return {
        '_': (msg != null && msg.trim().isNotEmpty)
            ? msg
            : 'Failed to update personal info.'
      };
    } catch (_) {
      return {'_': 'Failed to update personal info.'};
    }
  }
}

/// The URL AuthImage reads: an absolute URL as it is; a server path such as
/// /api/v1/employees/12/photo goes through the app's own client, which routes
/// it to the right module and adds your token.
String _photoRequestUrl(String url) => url;

/// "Pending salary setup" from PENDING_SALARY_SETUP.
String _statusWords(String? s) {
  if (s == null || s.isEmpty) return '—';
  final w = s.toLowerCase().replaceAll('_', ' ');
  return '${w[0].toUpperCase()}${w.substring(1)}';
}

/// Your photo, full size, pinch to zoom.
void _showMyPhoto(String url, String name) {
  Get.dialog(Dialog(
    backgroundColor: Colors.black,
    insetPadding: const EdgeInsets.all(12),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
        child: Row(children: [
          Expanded(
              child: Text('${name.isEmpty ? 'Your' : name} — photo',
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w600))),
          IconButton(
              onPressed: () => Get.back(),
              icon: const Icon(Icons.close_rounded, color: Colors.white)),
        ]),
      ),
      Flexible(
        child: InteractiveViewer(
          maxScale: 4,
          child: AuthImage(
            url: _photoRequestUrl(url),
            fit: BoxFit.contain,
            errorWidget: const Padding(
              padding: EdgeInsets.all(24),
              child: Text('The photo could not be opened.',
                  style: TextStyle(color: Colors.white70)),
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
    ]),
  ));
}

/// Your photo in a circle — the app bar, the sidebar and the profile sheet.
/// No photo (or before it is read, or when it cannot be opened): [fallback],
/// i.e. the initials avatar that was there before. Updates as soon as a new
/// photo is uploaded on My Profile.
class MyPhotoAvatar extends StatelessWidget {
  final double size;
  final Widget fallback;
  final Color? ringColor;
  const MyPhotoAvatar(
      {super.key, required this.size, required this.fallback, this.ringColor});

  @override
  Widget build(BuildContext context) {
    final me = MyProfileController.shared;
    return Obx(() {
      final url = me.photoUrl;
      final version = me.photoVersion.value;
      if (url == null) return fallback;
      return Container(
        width: size,
        height: size,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: ringColor == null
              ? null
              : Border.all(color: ringColor!, width: 2),
        ),
        child: AuthImage(
          key: ValueKey('$url#$version'),
          url: _photoRequestUrl(url),
          width: size,
          height: size,
          fit: BoxFit.cover,
          placeholder: fallback,
          errorWidget: fallback,
        ),
      );
    });
  }
}

class ProfilePage extends StatelessWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = Get.find<AuthController>();
    final me = MyProfileController.shared;
    return Obx(() {
      final t = ThemeController.to;
      return Scaffold(
        backgroundColor: t.bg,
        // Profile is pushed on top of the shell (Get.to) — replace the
        // hamburger with a back button so the user can return to whatever
        // they were on (Dashboard, Employees, …). The sidebar isn't
        // reachable while this page owns the top of the stack; popping
        // brings them back to it.
        appBar: SharedAppBar(
          title: 'My Profile',
          showMenuButton: false,
          leading: Padding(
            padding: const EdgeInsets.all(10),
            child: GestureDetector(
              onTap: () {
                if (Navigator.of(context).canPop()) {
                  Navigator.of(context).pop();
                } else {
                  Get.offAllNamed('/home');
                }
              },
              child: Container(
                decoration: BoxDecoration(
                  color: t.surfaceVar,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: t.border),
                ),
                child: Icon(
                  Icons.arrow_back_rounded,
                  color: t.textSec,
                  size: 20,
                ),
              ),
            ),
          ),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            _IdCard(auth: auth, t: t, me: me),
            const SizedBox(height: 16),
            _MyDetailsCard(me: me, t: t),
            const SizedBox(height: 16),
            // The portal's tabs: About me · My bank and PF · My documents ·
            // My pay · My leave · My attendance (only those you may see).
            MyProfileTabs(me: me),
            const SizedBox(height: 4),
            _StatsRow(t: t),
            const SizedBox(height: 20),
            _tile(
                t,
                Icons.notifications_outlined,
                'Notifications',
                'Your alerts — approvals, leave, payslips',
                () => Get.to(() => const NotificationsPage(),
                    transition: Transition.cupertino)),
            _tile(
                t,
                Icons.lock_outline_rounded,
                'Change Password',
                'Update your account password',
                () => Get.toNamed('/change-password')),
            _tile(
                t,
                Icons.devices_rounded,
                'Active Sessions',
                'Devices and browsers signed in to your account',
                () => Get.to(() => const ActiveSessionsPage(),
                    transition: Transition.cupertino)),
            // Fingerprint / face app lock — only on Android phones that
            // support it (hidden on web / Chrome).
            if (auth.appLockAvailable.value) _appLockTile(t, auth),
            _tile(t, Icons.language_rounded, 'Language', 'English (India)',
                () {}),
            _tile(
              t,
              t.isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
              t.isDark ? 'Switch to Light Mode' : 'Switch to Dark Mode',
              t.isDark
                  ? 'Currently using dark theme'
                  : 'Currently using light theme',
              () => ThemeController.to.toggle(),
            ),
            _tile(t, Icons.help_outline_rounded, 'Help & Support',
                'FAQs, contact us', () {}),
            _tile(t, Icons.info_outline_rounded, 'About HRMS', 'Version 1.0.0',
                () {}),
            const SizedBox(height: 8),
            Divider(color: t.border),
            const SizedBox(height: 8),
            // Sign out
            GestureDetector(
              onTap: auth.logout,
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppColors.dangerLight,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  border: Border.all(color: AppColors.danger.withOpacity(0.25)),
                ),
                child: Row(children: [
                  const Icon(Icons.logout_rounded,
                      color: AppColors.danger, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text('Sign out',
                            style: AppTextStyles.bodyMedium.copyWith(
                                color: AppColors.danger,
                                fontWeight: FontWeight.w600)),
                        Text('You will be returned to the login screen',
                            style: AppTextStyles.caption.copyWith(
                                color: AppColors.danger.withOpacity(0.7))),
                      ])),
                  const Icon(Icons.arrow_forward_ios_rounded,
                      size: 14, color: AppColors.danger),
                ]),
              ),
            ),
            const SizedBox(height: 32),
          ]),
        ),
      );
    });
  }

  /// Same look as [_tile], with an on/off switch instead of the chevron.
  /// Turning it on asks for fingerprint / face first (see setAppLock).
  Widget _appLockTile(ThemeController t, AuthController auth) {
    final on = auth.appLockEnabled.value;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      decoration: BoxDecoration(
          color: t.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: t.border),
          boxShadow: t.cardShadow),
      child: Row(children: [
        Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
                color: AppColors.accent.withOpacity(0.08),
                borderRadius: BorderRadius.circular(10)),
            child: const Icon(Icons.fingerprint_rounded,
                color: AppColors.accent, size: 20)),
        const SizedBox(width: 12),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Fingerprint / Face Unlock',
              style: AppTextStyles.bodyMedium
                  .copyWith(color: t.textPrimary, fontWeight: FontWeight.w500)),
          Text(
              on
                  ? 'On — asked each time you open the app'
                  : 'Off — lock the app with your fingerprint or face',
              style: AppTextStyles.caption.copyWith(color: t.textSec)),
        ])),
        Switch.adaptive(
          value: on,
          activeTrackColor: AppColors.accent,
          onChanged: (v) => auth.setAppLock(v),
        ),
      ]),
    );
  }

  Widget _tile(ThemeController t, IconData icon, String title, String subtitle,
      VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: t.border),
            boxShadow: t.cardShadow),
        child: Row(children: [
          Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                  color: AppColors.accent.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, color: AppColors.accent, size: 18)),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(title,
                    style: AppTextStyles.bodyMedium.copyWith(
                        color: t.textPrimary, fontWeight: FontWeight.w500)),
                Text(subtitle,
                    style: AppTextStyles.caption.copyWith(color: t.textSec)),
              ])),
          Icon(Icons.chevron_right_rounded, color: t.textTert, size: 18),
        ]),
      ),
    );
  }
}

// ── ID Card ────────────────────────────────────────────────────────────────────
class _IdCard extends StatelessWidget {
  final AuthController auth;
  final ThemeController t;
  final MyProfileController me;
  const _IdCard({required this.auth, required this.t, required this.me});

  @override
  Widget build(BuildContext context) => Obx(() => _card());

  /// Your photo when you have one (tap for full size), else your initials.
  Widget _avatar() {
    final initials = Center(
        child: Text(auth.userInitials.value,
            style: AppTextStyles.headingLarge
                .copyWith(color: Colors.white, fontSize: 22)));
    final url = me.photoUrl;
    final box = Container(
      width: 68,
      height: 68,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          gradient: const LinearGradient(
              colors: [Color(0xFF4F46E5), Color(0xFF7C3AED)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white.withOpacity(0.3), width: 2)),
      child: url == null
          ? initials
          : AuthImage(
              // A new key after an upload makes it read the new photo.
              key: ValueKey('$url#${me.photoVersion.value}'),
              url: _photoRequestUrl(url),
              width: 68,
              height: 68,
              fit: BoxFit.cover,
              placeholder: initials,
              errorWidget: initials,
            ),
    );
    if (url == null) return box;
    return GestureDetector(
      onTap: () => _showMyPhoto(url, me.fullName),
      child: Tooltip(message: 'View your photo', child: box),
    );
  }

  Widget _card() {
    final p = me.profile.value;
    final name =
        p != null && me.fullName.isNotEmpty ? me.fullName : auth.userName.value;
    final orgLines = <String>[
      if ((p?['departmentName'] ?? '').toString().isNotEmpty)
        p!['departmentName'].toString(),
      if ((p?['branchName'] ?? '').toString().isNotEmpty)
        p!['branchName'].toString(),
      if ((p?['designationName'] ?? '').toString().isNotEmpty)
        p!['designationName'].toString(),
    ];
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
            colors: [Color(0xFF1E293B), Color(0xFF312E81)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
              color: const Color(0xFF1E293B).withOpacity(0.4),
              blurRadius: 20,
              offset: const Offset(0, 8))
        ],
      ),
      child: Stack(children: [
        Positioned(
            top: -30,
            right: -30,
            child: Container(
                width: 140,
                height: 140,
                decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withOpacity(0.05)))),
        Positioned(
            bottom: -20,
            left: -20,
            child: Container(
                width: 100,
                height: 100,
                decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0xFF4F46E5).withOpacity(0.2)))),
        Padding(
          padding: const EdgeInsets.all(24),
          child: Column(children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _avatar(),
              const SizedBox(width: 16),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(6)),
                        child: const Text('HRMS',
                            style: TextStyle(
                                color: Colors.white70,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.5))),
                    const SizedBox(height: 6),
                    Text(name,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3)),
                    const SizedBox(height: 4),
                    Text(auth.roleDisplay,
                        style: TextStyle(
                            color: Colors.white.withOpacity(0.7),
                            fontSize: 13)),
                    // Your code ("~" and your custom code under it), then
                    // department, branch and designation — as the portal.
                    if (p != null) ...[
                      const SizedBox(height: 6),
                      Text(me.systemCode,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w600)),
                      if (me.customCodeNote != null)
                        Text(me.customCodeNote!,
                            style: TextStyle(
                                color: Colors.white.withOpacity(0.7),
                                fontSize: 11,
                                fontFamily: 'monospace')),
                      for (final line in orgLines)
                        Text(line,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: Colors.white.withOpacity(0.7),
                                fontSize: 12)),
                    ],
                  ])),
              Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(10)),
                  child: const Icon(Icons.business_rounded,
                      color: Colors.white, size: 18)),
            ]),
            const SizedBox(height: 20),
            Divider(color: Colors.white.withOpacity(0.15), height: 1),
            const SizedBox(height: 16),
            Row(children: [
              _idField('Company', auth.companyName.value),
              _vDivider(),
              _idField('Role', auth.roleDisplay),
              _vDivider(),
              // Your real status once your record is read.
              _idField('Status',
                  p != null ? _statusWords(p['status']?.toString()) : 'Active'),
            ]),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white.withOpacity(0.15))),
              child: Row(children: [
                const Icon(Icons.badge_rounded,
                    color: Colors.white54, size: 16),
                const SizedBox(width: 8),
                // Real identity strip — the signed-in user's email (was a
                // hardcoded placeholder badge before).
                Expanded(
                  child: Text(
                      auth.userEmail.value.isNotEmpty
                          ? auth.userEmail.value.toUpperCase()
                          : 'HRMS EMPLOYEE',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                          fontFamily: 'monospace',
                          letterSpacing: 1.1)),
                ),
                const SizedBox(width: 8),
                const Icon(Icons.verified_rounded,
                    color: Color(0xFF6EE7B7), size: 16),
              ]),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _idField(String label, String value) => Expanded(
          child: Column(children: [
        Text(label,
            style: const TextStyle(
                color: Colors.white54,
                fontSize: 10,
                fontWeight: FontWeight.w500,
                letterSpacing: 0.5)),
        const SizedBox(height: 4),
        Text(value,
            style: const TextStyle(
                color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis),
      ]));

  Widget _vDivider() => Container(
      width: 1,
      height: 28,
      margin: const EdgeInsets.symmetric(horizontal: 8),
      color: Colors.white.withOpacity(0.15));
}

// ── Stats Row — REAL workforce numbers from the dashboard summary ─────────────
// why: this row previously showed hardcoded mock values (47 / 38 / 80.9%).
// The DashboardController is registered by the shell's Dashboard tab, so its
// already-fetched workforce summary is reused here; the row hides itself when
// the data isn't loaded rather than showing fake numbers.
class _StatsRow extends StatelessWidget {
  final ThemeController t;
  const _StatsRow({required this.t});

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<DashboardController>()) {
      return const SizedBox.shrink();
    }
    final dash = Get.find<DashboardController>();
    return Obx(() {
      final w = dash.workforce.value;
      if (w == null) return const SizedBox.shrink();
      return Row(children: [
        _stat(t, '${w.totalEmployees}', 'Total Employees', AppColors.accent),
        const SizedBox(width: 10),
        _stat(t, '${w.working}', 'Working', AppColors.success),
        const SizedBox(width: 10),
        _stat(t, '${w.pendingOnboarding}', 'Pending Onboarding',
            AppColors.warning),
      ]);
    });
  }

  Widget _stat(ThemeController t, String value, String label, Color color) =>
      Expanded(
          child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: t.border),
            boxShadow: t.cardShadow),
        child: Column(children: [
          Text(value,
              style: AppTextStyles.numericMedium
                  .copyWith(color: color, fontSize: 18)),
          const SizedBox(height: 4),
          Text(label,
              style: AppTextStyles.caption
                  .copyWith(color: t.textSec, fontSize: 10),
              textAlign: TextAlign.center),
        ]),
      ));
}

// ── My details — what you may see, and "Edit my details" ──────────────────────
class _MyDetailsCard extends StatelessWidget {
  final MyProfileController me;
  final ThemeController t;
  const _MyDetailsCard({required this.me, required this.t});

  BoxDecoration get _box => BoxDecoration(
      color: t.surface,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      border: Border.all(color: t.border),
      boxShadow: t.cardShadow);

  Widget _fact(String label, String? value) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
              width: 112,
              child: Text(label,
                  style: AppTextStyles.caption.copyWith(color: t.textTert))),
          Expanded(
              child: Text((value == null || value.trim().isEmpty) ? '—' : value,
                  style: AppTextStyles.bodySmall.copyWith(
                      color: t.textPrimary, fontWeight: FontWeight.w500))),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      if (me.loading.value && me.profile.value == null) {
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(24),
          decoration: _box,
          child: const Center(
              child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2))),
        );
      }

      // No employee record: who you are, nothing to edit.
      if (me.showAccount.value) {
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: _box,
          child: Text(
              'Your login is not linked to an employee record, so there are '
              'no personal, bank, pay or leave details to show here.',
              style: AppTextStyles.bodySmall.copyWith(color: t.textSec)),
        );
      }

      if (me.failed.value || me.profile.value == null) {
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: _box,
          child: Column(children: [
            Text('Could not load your profile',
                style:
                    AppTextStyles.headingSmall.copyWith(color: t.textPrimary)),
            const SizedBox(height: 4),
            Text(
                'Something went wrong while reading your profile. Try again '
                'in a moment.',
                textAlign: TextAlign.center,
                style: AppTextStyles.caption.copyWith(color: t.textSec)),
            const SizedBox(height: 10),
            OutlinedButton(onPressed: me.load, child: const Text('Try again')),
          ]),
        );
      }

      final p = me.profile.value!;
      final joined = DateTime.tryParse((p['joiningDate'] ?? '').toString());
      final last4 = (p['aadhaarLast4'] ?? '').toString();
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: _box,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text('My details',
                  style: AppTextStyles.headingSmall
                      .copyWith(color: t.textPrimary)),
            ),
            TextButton.icon(
              onPressed: () => Get.to(() => EditMyDetailsPage(me: me),
                  transition: Transition.cupertino),
              icon: const Icon(Icons.edit_rounded, size: 16),
              label: const Text('Edit my details'),
            ),
          ]),
          const SizedBox(height: 8),
          _fact('Email', p['email']?.toString()),
          _fact('Mobile', (p['phone'] ?? p['mobileNumber'])?.toString()),
          _fact('Joined',
              joined == null ? null : DateFormat('dd MMM yyyy').format(joined)),
          _fact('Blood group', p['bloodGroup']?.toString()),
          _fact('Current address', p['currentAddress']?.toString()),
          _fact('Aadhaar', last4.isEmpty ? null : 'xxxx-xxxx-$last4'),
        ]),
      );
    });
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// EDIT MY DETAILS — the portal's EditProfilePage: Identity + Personal Info
// ═══════════════════════════════════════════════════════════════════════════════

/// Digits only, never more than ten — typed or pasted. A pasted
/// "+91 98765 43210" or "098765 43210" keeps its ten digits (the portal's
/// mobile box).
class _MobileDigitsFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    var digits = newValue.text.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 12 && digits.startsWith('91')) {
      digits = digits.substring(2);
    } else if (digits.length == 11 && digits.startsWith('0')) {
      digits = digits.substring(1);
    }
    if (digits.length > 10) digits = digits.substring(0, 10);
    return TextEditingValue(
        text: digits,
        selection: TextSelection.collapsed(offset: digits.length));
  }
}

/// A saved mobile number as its box shows it: "+91 98765 43210" → 9876543210.
String _mobileForBox(String? value) {
  if (value == null) return '';
  final text = value.replaceAll(RegExp(r'\s'), '');
  if (!RegExp(r'^\+?[\d().-]+$').hasMatch(text)) return text;
  final digits = text.replaceAll(RegExp(r'\D'), '');
  if (digits.length == 12 && digits.startsWith('91'))
    return digits.substring(2);
  if (digits.length == 11 && digits.startsWith('0')) return digits.substring(1);
  return digits.length == 10 ? digits : text;
}

/// An address's tidy text — trimmed, every run of whitespace one space.
String _tidyAddress(String v) => v.replaceAll(RegExp(r'\s+'), ' ').trim();

class EditMyDetailsPage extends StatefulWidget {
  final MyProfileController me;
  const EditMyDetailsPage({super.key, required this.me});

  @override
  State<EditMyDetailsPage> createState() => _EditMyDetailsPageState();
}

class _EditMyDetailsPageState extends State<EditMyDetailsPage> {
  static const _bloodGroups = [
    'A+',
    'A-',
    'B+',
    'B-',
    'AB+',
    'AB-',
    'O+',
    'O-'
  ];
  static const _addressMin = 15;

  final _phone = TextEditingController();
  final _address = TextEditingController();
  String _blood = '';
  String _loadedAddress = '';
  Map<String, String> _errors = {};
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final p = widget.me.profile.value ?? const {};
    _phone.text = _mobileForBox(p['phone']?.toString());
    _loadedAddress = (p['currentAddress'] ?? '').toString();
    _address.text = _loadedAddress;
    final b = (p['bloodGroup'] ?? '').toString();
    _blood = _bloodGroups.contains(b) ? b : '';
  }

  @override
  void dispose() {
    _phone.dispose();
    _address.dispose();
    super.dispose();
  }

  /// The portal's checks: phone exactly 10 digits when given; a NEW or
  /// CHANGED address of at least 15 characters (the address loaded passes
  /// as it is); at most 500 characters.
  Map<String, String> _validate() {
    final e = <String, String>{};
    final phone = _phone.text.trim();
    if (phone.isNotEmpty && !RegExp(r'^[0-9]{10}$').hasMatch(phone)) {
      e['phone'] = 'Phone must be exactly 10 digits';
    }
    final addr = _address.text;
    final tidy = _tidyAddress(addr);
    final changed = tidy != _tidyAddress(_loadedAddress);
    if (changed && tidy.isNotEmpty && tidy.runes.length < _addressMin) {
      e['currentAddress'] = 'Current address is too short — enter at least '
          '$_addressMin characters (house, street, town and PIN).';
    } else if (addr.length > 500) {
      e['currentAddress'] = 'Current address must be at most 500 characters';
    }
    return e;
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    final problems = _validate();
    setState(() => _errors = problems);
    if (problems.isNotEmpty) return;
    setState(() => _saving = true);
    final result = await widget.me.saveDetails(
      phone: _phone.text.trim(),
      currentAddress: _address.text,
      bloodGroup: _blood,
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      _errors = result ?? {};
    });
    if (result == null) {
      _loadedAddress = _address.text;
      Get.snackbar('Saved', 'Personal info updated.',
          backgroundColor: AppColors.success,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          margin: const EdgeInsets.all(16));
    } else if (result.containsKey('_')) {
      Get.snackbar('Not saved', result['_']!,
          backgroundColor: AppColors.danger,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          margin: const EdgeInsets.all(16));
    }
  }

  InputDecoration _deco(ThemeController t, String label,
          {String? hint, String? error, String? helper}) =>
      InputDecoration(
        labelText: label,
        hintText: hint,
        errorText: error,
        helperText: helper,
        errorMaxLines: 3,
        filled: true,
        fillColor: t.surfaceVar,
        labelStyle: AppTextStyles.bodySmall.copyWith(color: t.textSec),
        hintStyle: AppTextStyles.bodySmall.copyWith(color: t.textTert),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: t.border)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: t.border)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: const BorderSide(color: AppColors.accent, width: 1.5)),
      );

  Widget _section(ThemeController t, String title, String subtitle,
          List<Widget> children) =>
      Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: t.border),
            boxShadow: t.cardShadow),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              style: AppTextStyles.headingSmall.copyWith(color: t.textPrimary)),
          const SizedBox(height: 2),
          Text(subtitle,
              style: AppTextStyles.caption.copyWith(color: t.textSec)),
          const SizedBox(height: 14),
          ...children,
        ]),
      );

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final t = ThemeController.to;
      final me = widget.me;
      final p = me.profile.value ?? const <String, dynamic>{};
      final last4 = (p['aadhaarLast4'] ?? '').toString();
      final verified = p['aadhaarVerified'] == true;
      final url = me.photoUrl;
      final name = me.fullName;

      return Scaffold(
        backgroundColor: t.bg,
        appBar: SharedAppBar(
          title: 'Edit Profile',
          subtitle: 'My Profile › Edit Profile',
          showMenuButton: false,
          leading: Padding(
            padding: const EdgeInsets.all(10),
            child: GestureDetector(
              onTap: () => Navigator.of(context).maybePop(),
              child: Container(
                decoration: BoxDecoration(
                  color: t.surfaceVar,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: t.border),
                ),
                child:
                    Icon(Icons.arrow_back_rounded, color: t.textSec, size: 20),
              ),
            ),
          ),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            // ── Who you are: photo + name + code ──
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                  color: t.surface,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  border: Border.all(color: t.border),
                  boxShadow: t.cardShadow),
              child: Row(children: [
                _PhotoUploader(me: me),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name.isEmpty ? 'You' : name,
                            style: AppTextStyles.headingSmall
                                .copyWith(color: t.textPrimary)),
                        const SizedBox(height: 2),
                        Text(me.systemCode,
                            style: AppTextStyles.caption.copyWith(
                                color: t.textSec, fontFamily: 'monospace')),
                        const SizedBox(height: 4),
                        // "Upload photo" / "Change photo" — as the portal.
                        GestureDetector(
                          onTap:
                              me.uploadingPhoto.value ? null : me.changePhoto,
                          child: Text(
                              me.uploadingPhoto.value
                                  ? 'Uploading photo…'
                                  : (url == null
                                      ? 'Upload photo'
                                      : 'Change photo'),
                              style: AppTextStyles.bodySmall.copyWith(
                                  color: AppColors.accent,
                                  fontWeight: FontWeight.w600)),
                        ),
                      ]),
                ),
              ]),
            ),

            // ── Identity: your Aadhaar on file (read-only) ──
            _section(t, 'Identity', 'Your Aadhaar on file', [
              if (last4.isNotEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                      color: t.bg,
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(color: t.border)),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                            spacing: 10,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text.rich(TextSpan(children: [
                                TextSpan(
                                    text: 'Aadhaar: ',
                                    style: AppTextStyles.bodySmall.copyWith(
                                        color: t.textPrimary,
                                        fontWeight: FontWeight.w700)),
                                TextSpan(
                                    text: 'xxxx-xxxx-$last4',
                                    style: AppTextStyles.bodySmall.copyWith(
                                        color: t.textPrimary,
                                        fontFamily: 'monospace')),
                              ])),
                              verified
                                  ? Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(
                                          color: AppColors.success,
                                          borderRadius:
                                              BorderRadius.circular(100)),
                                      child: const Text('VERIFIED',
                                          style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 10,
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: 0.5)))
                                  : Text('Not yet verified',
                                      style: AppTextStyles.caption
                                          .copyWith(color: t.textSec)),
                            ]),
                        const SizedBox(height: 6),
                        Text('To change your Aadhaar, please contact HR.',
                            style: AppTextStyles.caption
                                .copyWith(color: t.textSec)),
                      ]),
                )
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  // A one-sided border can't take rounded corners in Flutter.
                  decoration: const BoxDecoration(
                      color: AppColors.warningLight,
                      border: Border(
                          left:
                              BorderSide(color: AppColors.warning, width: 3))),
                  child: Text(
                      'No Aadhaar on file. Please contact HR to add your '
                      'Aadhaar — it is required for payroll, PF, and ESIC '
                      'compliance.',
                      style:
                          AppTextStyles.caption.copyWith(color: t.textPrimary)),
                ),
            ]),

            // ── Personal Info: phone, current address, blood group ──
            _section(
                t, 'Personal Info', 'Phone, current address, blood group', [
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                autofillHints: const [AutofillHints.telephoneNumberNational],
                inputFormatters: [_MobileDigitsFormatter()],
                style: AppTextStyles.bodyMedium.copyWith(color: t.textPrimary),
                decoration: _deco(t, 'Mobile Number',
                    hint: '10-digit mobile number', error: _errors['phone']),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                value: _blood,
                isExpanded: true,
                dropdownColor: t.surface,
                style: AppTextStyles.bodyMedium.copyWith(color: t.textPrimary),
                decoration:
                    _deco(t, 'Blood Group', error: _errors['bloodGroup']),
                items: [
                  const DropdownMenuItem(
                      value: '', child: Text('Select blood group')),
                  ..._bloodGroups
                      .map((g) => DropdownMenuItem(value: g, child: Text(g))),
                ],
                onChanged: (v) => setState(() => _blood = v ?? ''),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _address,
                minLines: 3,
                maxLines: 5,
                maxLength: 500,
                textCapitalization: TextCapitalization.sentences,
                style: AppTextStyles.bodyMedium.copyWith(color: t.textPrimary),
                decoration: _deco(t, 'Current Address',
                    hint: 'Enter your current residential address',
                    helper: 'At least $_addressMin characters',
                    error: _errors['currentAddress']),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: ElevatedButton(
                  onPressed: _saving ? null : _save,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.md)),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 18, vertical: 12),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Text('Save Personal Info'),
                ),
              ),
            ]),

            // ── Emergency Contacts + Bank Accounts (Edit Profile) ──
            if (me.employeeId != null) ...[
              EmergencyContactsEditor(
                  employeeId: me.employeeId!, onChanged: me.load),
              BankAccountsEditor(
                  employeeId: me.employeeId!,
                  holder: me.fullName,
                  onChanged: me.load),
            ],

            // ── Done ──
            SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: const Text('Done'),
              ),
            ),
            const SizedBox(height: 24),
          ]),
        ),
      );
    });
  }
}

// ── The photo circle on Edit Profile (ProfilePhotoUploader) ───────────────────
/// No photo: the grey circle with a camera, as on the portal. A photo: the
/// photo with a small camera badge. Tapping either uploads / changes it.
class _PhotoUploader extends StatelessWidget {
  final MyProfileController me;
  const _PhotoUploader({required this.me});

  static const double _size = 72;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final url = me.photoUrl;
      final busy = me.uploadingPhoto.value;
      final camera = Container(
        color: const Color(0xFF6B7280),
        child: const Center(
            child: Icon(Icons.photo_camera_outlined,
                color: Colors.white, size: 30)),
      );
      return Tooltip(
        message: url == null ? 'Upload photo' : 'Change photo',
        child: GestureDetector(
          onTap: busy ? null : me.changePhoto,
          child: SizedBox(
            width: _size,
            height: _size,
            child: Stack(clipBehavior: Clip.none, children: [
              Container(
                width: _size,
                height: _size,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 3),
                  boxShadow: [
                    BoxShadow(
                        color: Colors.black.withOpacity(0.15),
                        blurRadius: 10,
                        offset: const Offset(0, 3))
                  ],
                ),
                child: url == null
                    ? camera
                    : AuthImage(
                        key: ValueKey('$url#${me.photoVersion.value}'),
                        url: _photoRequestUrl(url),
                        width: _size,
                        height: _size,
                        fit: BoxFit.cover,
                        errorWidget: camera,
                      ),
              ),
              if (url != null && !busy)
                Positioned(
                  right: -2,
                  bottom: -2,
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: AppColors.accent,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                    ),
                    child: const Icon(Icons.photo_camera_rounded,
                        color: Colors.white, size: 13),
                  ),
                ),
              if (busy)
                Container(
                  width: _size,
                  height: _size,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.black.withOpacity(0.45)),
                  child: const Center(
                      child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                              strokeWidth: 2.5, color: Colors.white))),
                ),
            ]),
          ),
        ),
      );
    });
  }
}

// ── "Adjust your photo" — round crop with drag + pinch / slider zoom ─────────
/// The portal's crop modal (react-easy-crop, aspect 1, round, zoom 1–3,
/// restrictPosition): the photo always covers the frame. Save Photo draws the
/// framed square at 300×300 and returns its bytes; Cancel returns nothing.
class _PhotoCropPage extends StatefulWidget {
  final ui.Image image;
  const _PhotoCropPage({required this.image});

  @override
  State<_PhotoCropPage> createState() => _PhotoCropPageState();
}

class _PhotoCropPageState extends State<_PhotoCropPage> {
  static const int _out = 300; // the size the server stores
  static const double _minZoom = 1, _maxZoom = 3;

  double _zoom = 1, _baseZoom = 1;
  Offset _offset = Offset.zero,
      _baseOffset = Offset.zero,
      _focal0 = Offset.zero;
  double _view = 300;
  bool _saving = false;

  double get _iw => widget.image.width.toDouble();
  double get _ih => widget.image.height.toDouble();

  /// Screen pixels per image pixel: "cover" the frame, times the zoom.
  double _scale(double view) => math.max(view / _iw, view / _ih) * _zoom;

  /// Keep the frame covered (restrictPosition).
  Offset _clamp(Offset o, double view) {
    final s = _scale(view);
    final maxX = math.max(0.0, (_iw * s - view) / 2);
    final maxY = math.max(0.0, (_ih * s - view) / 2);
    return Offset(o.dx.clamp(-maxX, maxX), o.dy.clamp(-maxY, maxY));
  }

  void _setZoom(double z) => setState(() {
        _zoom = z.clamp(_minZoom, _maxZoom);
        _offset = _clamp(_offset, _view);
      });

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final view = _view;
      final s = _scale(view);
      final o = _clamp(_offset, view);
      final left = (view - _iw * s) / 2 + o.dx;
      final top = (view - _ih * s) / 2 + o.dy;
      // The frame, in the image's own pixels.
      final src = Rect.fromLTWH(-left / s, -top / s, view / s, view / s);
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawImageRect(
        widget.image,
        src,
        Rect.fromLTWH(0, 0, _out.toDouble(), _out.toDouble()),
        Paint()..filterQuality = FilterQuality.high,
      );
      final picture = recorder.endRecording();
      final img = await picture.toImage(_out, _out);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      picture.dispose();
      if (!mounted) return;
      Navigator.of(context).pop(data?.buffer.asUint8List());
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      Get.snackbar('Photo', 'Could not crop the image.',
          backgroundColor: AppColors.danger,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          margin: const EdgeInsets.all(16));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF111827),
      body: SafeArea(
        child: Column(children: [
          const SizedBox(height: 20),
          const Text('Adjust your photo',
              style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text('Drag to reposition · pinch or use the slider to zoom',
              style: TextStyle(
                  color: Colors.white.withOpacity(0.7), fontSize: 13)),
          Expanded(
            child: LayoutBuilder(builder: (context, c) {
              final view = math.max(120.0,
                  math.min(math.min(c.maxWidth, c.maxHeight) - 48, 360.0));
              _view = view;
              final s = _scale(view);
              final w = _iw * s, h = _ih * s;
              final o = _clamp(_offset, view);
              return Center(
                child: Listener(
                  // mouse wheel zoom on the web build (zoomWithScroll)
                  onPointerSignal: (e) {
                    if (e is PointerScrollEvent) {
                      _setZoom(_zoom - e.scrollDelta.dy / 500);
                    }
                  },
                  child: GestureDetector(
                    onScaleStart: (d) {
                      _baseZoom = _zoom;
                      _baseOffset = _clamp(_offset, view);
                      _focal0 = d.focalPoint;
                    },
                    onScaleUpdate: (d) => setState(() {
                      _zoom = (_baseZoom * d.scale).clamp(_minZoom, _maxZoom);
                      _offset =
                          _clamp(_baseOffset + (d.focalPoint - _focal0), view);
                    }),
                    child: SizedBox(
                      width: view,
                      height: view,
                      child: ClipRect(
                        child: Stack(children: [
                          Positioned(
                            left: (view - w) / 2 + o.dx,
                            top: (view - h) / 2 + o.dy,
                            width: w,
                            height: h,
                            child:
                                RawImage(image: widget.image, fit: BoxFit.fill),
                          ),
                          const Positioned.fill(
                              child: IgnorePointer(
                                  child: CustomPaint(painter: _RoundFrame()))),
                        ]),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Row(children: [
              const Text('Zoom', style: TextStyle(color: Colors.white70)),
              Expanded(
                child: Slider(
                  value: _zoom,
                  min: _minZoom,
                  max: _maxZoom,
                  activeColor: AppColors.accent,
                  onChanged: _saving ? null : _setZoom,
                ),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 20),
            child: Row(children: [
              Expanded(
                child: TextButton(
                  onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  child: const Text('Cancel',
                      style: TextStyle(color: Colors.white70)),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  onPressed: _saving ? null : _save,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.md)),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Text('Save Photo'),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Dims everything outside the round frame and outlines it (cropShape round).
class _RoundFrame extends CustomPainter {
  const _RoundFrame();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final circle = Path()..addOval(rect.deflate(1));
    canvas.drawPath(
      Path.combine(PathOperation.difference, Path()..addRect(rect), circle),
      Paint()..color = Colors.black.withOpacity(0.55),
    );
    canvas.drawPath(
      circle,
      Paint()
        ..color = Colors.white.withOpacity(0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_RoundFrame oldDelegate) => false;
}
