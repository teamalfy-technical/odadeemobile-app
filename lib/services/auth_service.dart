import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:odadee/services/app_secure_storage.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:uuid/uuid.dart';
import 'package:odadee/config/api_config.dart';
import 'package:odadee/navigation_service.dart';
import 'package:odadee/Screens/Authentication/SignIn/sgin_in_screen.dart';
import 'package:odadee/Screens/Dashboard/dashboard_screen.dart';
import 'package:odadee/services/year_group_service.dart';
import 'package:odadee/utils/logger.dart';

class AuthService {
  static final AuthService _instance = AuthService._internal();
  factory AuthService() => _instance;
  AuthService._internal();

  final storage = const AppSecureStorage();

  // Prevents multiple simultaneous redirects when several requests
  // hit an expired session at the same time.
  bool _isRedirectingToLogin = false;

  /// Clears the session and forces navigation to the login screen.
  /// Safe to call from anywhere (services, interceptors, etc.) since it
  /// uses the global navigator key instead of a BuildContext.
  Future<void> _forceLogoutAndRedirectToLogin() async {
    await _clearStorage();

    if (_isRedirectingToLogin) return;
    _isRedirectingToLogin = true;

    final navigator = NavigationService.navigatorKey.currentState;
    if (navigator != null) {
      navigator.pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => SignInScreen()),
        (route) => false,
      );
    }

    _isRedirectingToLogin = false;
  }

  Future<Map<String, dynamic>> login(String email, String password) async {
    try {
      final deviceId = await _getOrCreateDeviceId();
      final deviceInfo = await _getDeviceInfo();

      final loginUrl = '${ApiConfig.baseUrl}${ApiConfig.loginEndpoint}';
      final loginHeaders = {'Content-Type': 'application/json'};
      final loginBody = {
        'email': email,
        'password': '***',
        'deviceInfo': {
          'deviceId': deviceId,
          'deviceName': deviceInfo['deviceName'],
          'deviceType': deviceInfo['deviceType'],
          'deviceModel': deviceInfo['deviceModel'],
          'osName': deviceInfo['osName'],
          'osVersion': deviceInfo['osVersion'],
          'appVersion': ApiConfig.appVersion,
        },
      };
      ApiLogger.logRequest(loginUrl, headers: loginBody, body: loginBody);

      final response = await http.post(
        Uri.parse(loginUrl),
        headers: loginHeaders,
        body: jsonEncode({
          'email': email,
          'password': password,
          'deviceInfo': {
            'deviceId': deviceId,
            'deviceName': deviceInfo['deviceName'],
            'deviceType': deviceInfo['deviceType'],
            'deviceModel': deviceInfo['deviceModel'],
            'osName': deviceInfo['osName'],
            'osVersion': deviceInfo['osVersion'],
            'appVersion': ApiConfig.appVersion,
          },
        }),
      );
      ApiLogger.logResponse(response.statusCode, body: response.body);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        await _storeTokens(data['accessToken'], data['refreshToken']);
        await _storeUser(data['user']);
        // A fresh session must not reuse dashboard data (or a cached failed
        // future) or the previous user's year group from a previous session.
        DashboardScreen.clearCache();
        YearGroupService.clearCache();
        return data;
      } else {
        final error = jsonDecode(response.body);
        throw Exception(error['message'] ?? 'Login failed');
      }
    } catch (e) {
      debugPrint('Login error: $e');
      rethrow;
    }
  }

  Future<Map<String, dynamic>> register({
    required String email,
    required String password,
    required String firstName,
    required String lastName,
    required int graduationYear,
    String? yearGroupId,
    String? phoneNumber,
    String? invitationToken,
  }) async {
    try {
      final deviceId = await _getOrCreateDeviceId();
      final deviceInfo = await _getDeviceInfo();

      final registerUrl = '${ApiConfig.baseUrl}/api/auth/mobile/register';
      ApiLogger.logRequest(
        registerUrl,
        headers: {'Content-Type': 'application/json'},
        body: {
          'email': email,
          'password': '***',
          'firstName': firstName,
          'lastName': lastName,
          'graduationYear': graduationYear,
          if (yearGroupId != null) 'yearGroupId': yearGroupId,
          if (phoneNumber != null) 'phoneNumber': phoneNumber,
          if (invitationToken != null) 'invitationToken': invitationToken,
        },
      );

      final response = await http.post(
        Uri.parse(registerUrl),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': email,
          'password': password,
          'firstName': firstName,
          'lastName': lastName,
          'graduationYear': graduationYear,
          if (yearGroupId != null) 'yearGroupId': yearGroupId,
          if (phoneNumber != null) 'phoneNumber': phoneNumber,
          if (invitationToken != null) 'invitationToken': invitationToken,
          'deviceInfo': {
            'deviceId': deviceId,
            'deviceName': deviceInfo['deviceName'],
            'deviceType': deviceInfo['deviceType'],
            'deviceModel': deviceInfo['deviceModel'],
            'osName': deviceInfo['osName'],
            'osVersion': deviceInfo['osVersion'],
            'appVersion': ApiConfig.appVersion,
            'pushNotificationToken': null,
          },
        }),
      );
      ApiLogger.logResponse(response.statusCode, body: response.body);

      final contentType = response.headers['content-type'] ?? '';
      if (!contentType.contains('application/json')) {
        throw Exception('Server error. Please try again later.');
      }

      if (response.statusCode == 200 || response.statusCode == 201) {
        final data = jsonDecode(response.body);
        if (data['accessToken'] != null && data['refreshToken'] != null) {
          await _storeTokens(data['accessToken'], data['refreshToken']);
          await _storeUser(data['user']);
          DashboardScreen.clearCache();
          YearGroupService.clearCache();
        }
        return data;
      } else {
        final error = jsonDecode(response.body);
        throw Exception(error['message'] ?? 'Registration failed');
      }
    } catch (e) {
      debugPrint('Registration error: $e');
      rethrow;
    }
  }

  Future<String> refreshToken() async {
    try {
      final refreshToken = await storage.read(key: 'refresh_token');

      if (refreshToken == null) {
        // Clear invalid session state
        debugPrint(
          'No refresh token available - clearing storage and requiring re-login',
        );
        await _forceLogoutAndRedirectToLogin();
        throw Exception('Session expired, please login again');
      }

      final refreshUrl = '${ApiConfig.baseUrl}${ApiConfig.refreshEndpoint}';
      ApiLogger.logRequest(
        refreshUrl,
        headers: {'Content-Type': 'application/json'},
      );

      final response = await http.post(
        Uri.parse(refreshUrl),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'refreshToken': refreshToken}),
      );
      ApiLogger.logResponse(response.statusCode, body: response.body);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        await storage.write(key: 'access_token', value: data['accessToken']);
        return data['accessToken'];
      } else {
        await _forceLogoutAndRedirectToLogin();
        throw Exception('Session expired, please login again');
      }
    } catch (e) {
      debugPrint('Token refresh error: $e');
      // Ensure storage is cleared and user is sent to login on any refresh failure
      await _forceLogoutAndRedirectToLogin();
      rethrow;
    }
  }

  Future<Map<String, dynamic>> requestMagicLink(String email) async {
    try {
      final url = '${ApiConfig.baseUrl}/api/auth/magic-link/request';
      ApiLogger.logRequest(
        url,
        headers: {'Content-Type': 'application/json'},
        body: {'email': email},
      );
      final response = await http.post(
        Uri.parse(url),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'email': email}),
      );
      ApiLogger.logResponse(response.statusCode, body: response.body);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        return {
          'success': true,
          'message': data['message'] ?? 'Magic link sent to your email',
        };
      } else {
        final error = jsonDecode(response.body);
        return {
          'success': false,
          'message': error['message'] ?? 'Failed to send magic link',
        };
      }
    } catch (e) {
      debugPrint('Magic link request error: $e');
      return {'success': false, 'message': 'Network error. Please try again.'};
    }
  }

  Future<Map<String, dynamic>> verifyMagicLink(String token) async {
    try {
      final url = '${ApiConfig.baseUrl}/api/auth/magic-link/validate/$token';
      ApiLogger.logRequest(url, headers: {'Content-Type': 'application/json'});
      final response = await http.get(
        Uri.parse(url),
        headers: {'Content-Type': 'application/json'},
      );
      ApiLogger.logResponse(response.statusCode, body: response.body);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        // For web, this creates a session cookie (no JWT tokens returned)
        // For mobile apps, use password login instead
        if (data['user'] != null) {
          await _storeUser(data['user']);

          // For web platform: Store a flag to indicate authenticated via session cookie
          if (kIsWeb) {
            await storage.write(key: 'access_token', value: 'web_session_auth');
            await storage.write(key: 'auth_type', value: 'web_session');
          }

          return {'success': true, 'user': data['user']};
        } else {
          throw Exception('No user data returned from magic link');
        }
      } else {
        final error = jsonDecode(response.body);
        throw Exception(error['message'] ?? 'Invalid or expired magic link');
      }
    } catch (e) {
      debugPrint('Magic link verification error: $e');
      rethrow;
    }
  }

  Future<void> logout() async {
    try {
      final refreshToken = await storage.read(key: 'refresh_token');

      if (refreshToken != null) {
        try {
          await http.post(
            Uri.parse('${ApiConfig.baseUrl}${ApiConfig.logoutEndpoint}'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'refreshToken': refreshToken}),
          );
        } catch (e) {
          debugPrint('Logout API error: $e');
        }
      }

      await _clearStorage();
    } catch (e) {
      debugPrint('Logout error: $e');
      await _clearStorage();
    }
  }

  Future<void> logoutAllDevices() async {
    try {
      final accessToken = await storage.read(key: 'access_token');

      if (accessToken != null) {
        await http.post(
          Uri.parse('${ApiConfig.baseUrl}${ApiConfig.logoutAllEndpoint}'),
          headers: {'Authorization': 'Bearer $accessToken'},
        );
      }

      await _clearStorage();
    } catch (e) {
      debugPrint('Logout all devices error: $e');
      await _clearStorage();
    }
  }

  Future<Map<String, dynamic>> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    try {
      final body = <String, dynamic>{
        'currentPassword': currentPassword,
        'newPassword': newPassword,
      };

      final response = await authenticatedRequest(
        'POST',
        '/api/auth/change-password',
        body: body,
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        return {
          'success': true,
          'message': data['message'] ?? 'Password changed successfully',
        };
      } else {
        final error = jsonDecode(response.body);
        return {
          'success': false,
          'message': error['message'] ?? 'Failed to change password',
        };
      }
    } catch (e) {
      debugPrint('Change password error: $e');
      return {
        'success': false,
        'message': e.toString().replaceAll('Exception: ', ''),
      };
    }
  }

  Future<Map<String, dynamic>> getCurrentUser() async {
    try {
      final response = await authenticatedRequest('GET', ApiConfig.meEndpoint);

      if (response.statusCode == 200) {
        final responseData = jsonDecode(response.body);
        // API returns {user: {...}} structure, extract the nested user object
        final userData = responseData['user'] ?? responseData;
        await _storeUser(userData);
        return userData;
      } else {
        throw Exception('Failed to get user data');
      }
    } catch (e) {
      debugPrint('Get current user error: $e');
      rethrow;
    }
  }

  Future<http.Response> authenticatedRequest(
    String method,
    String endpoint, {
    Map<String, dynamic>? body,
    Map<String, String>? additionalHeaders,
  }) async {
    String? accessToken = await storage.read(key: 'access_token');
    final authType = await storage.read(key: 'auth_type');

    // For web session auth, don't use JWT Bearer token - rely on cookies
    if (kIsWeb && authType == 'web_session') {
      accessToken = null; // Browser will send session cookie automatically
    }

    final response = await _makeRequest(
      method,
      endpoint,
      accessToken,
      body,
      additionalHeaders,
    );

    // For web session auth, 401 means session expired - don't try to refresh
    if (response.statusCode == 401) {
      if (kIsWeb && authType == 'web_session') {
        await _forceLogoutAndRedirectToLogin();
        throw Exception('Session expired, please login again');
      }

      // For JWT auth, try to refresh token
      try {
        accessToken = await refreshToken();
        return await _makeRequest(
          method,
          endpoint,
          accessToken,
          body,
          additionalHeaders,
        );
      } catch (e) {
        // refreshToken() already cleared storage and redirected to login
        throw Exception('Authentication failed, please login again');
      }
    }

    return response;
  }

  Future<http.Response> _makeRequest(
    String method,
    String endpoint,
    String? token,
    Map<String, dynamic>? body,
    Map<String, String>? additionalHeaders,
  ) async {
    final uri = Uri.parse('${ApiConfig.baseUrl}$endpoint');
    final requestHeaders = {
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
      if (additionalHeaders != null) ...additionalHeaders,
    };

    ApiLogger.logRequest(uri.toString(), headers: requestHeaders, body: body);

    http.Response response;

    switch (method.toUpperCase()) {
      case 'GET':
        response = await http.get(uri, headers: requestHeaders);
      case 'POST':
        response = await http.post(
          uri,
          headers: requestHeaders,
          body: body != null ? jsonEncode(body) : null,
        );
      case 'PUT':
        response = await http.put(
          uri,
          headers: requestHeaders,
          body: body != null ? jsonEncode(body) : null,
        );
      case 'DELETE':
        response = await http.delete(uri, headers: requestHeaders);
      case 'PATCH':
        response = await http.patch(
          uri,
          headers: requestHeaders,
          body: body != null ? jsonEncode(body) : null,
        );
      default:
        throw Exception('Unsupported HTTP method: $method');
    }

    ApiLogger.logResponse(response.statusCode, body: response.body);
    return response;
  }

  Future<String> _getOrCreateDeviceId() async {
    String? deviceId = await storage.read(key: 'device_id');
    if (deviceId == null) {
      deviceId = const Uuid().v4();
      await storage.write(key: 'device_id', value: deviceId);
    }
    return deviceId;
  }

  Future<Map<String, String>> _getDeviceInfo() async {
    if (kIsWeb) {
      return {
        'deviceName': 'Web Browser',
        'deviceType': 'Web',
        'deviceModel': 'Browser',
        'osName': 'Web',
        'osVersion': 'N/A',
      };
    }

    final deviceInfo = DeviceInfoPlugin();

    try {
      if (Platform.isAndroid) {
        final androidInfo = await deviceInfo.androidInfo;
        return {
          'deviceName': androidInfo.model,
          'deviceType': 'Android',
          'deviceModel': androidInfo.model,
          'osName': 'Android',
          'osVersion': androidInfo.version.release,
        };
      } else if (Platform.isIOS) {
        final iosInfo = await deviceInfo.iosInfo;
        return {
          'deviceName': iosInfo.name,
          'deviceType': 'iOS',
          'deviceModel': iosInfo.model,
          'osName': 'iOS',
          'osVersion': iosInfo.systemVersion,
        };
      }
    } catch (e) {
      debugPrint('Error getting device info: $e');
    }

    return {
      'deviceName': 'Unknown',
      'deviceType': 'Unknown',
      'deviceModel': 'Unknown',
      'osName': 'Unknown',
      'osVersion': 'Unknown',
    };
  }

  Future<void> _storeTokens(String accessToken, String refreshToken) async {
    await storage.write(key: 'access_token', value: accessToken);
    await storage.write(key: 'refresh_token', value: refreshToken);
  }

  Future<void> _storeUser(Map<String, dynamic> user) async {
    await storage.write(key: 'user_data', value: jsonEncode(user));

    await storage.write(key: 'user_id', value: user['id']?.toString() ?? '');
    await storage.write(
      key: 'user_email',
      value: user['email']?.toString() ?? '',
    );
    await storage.write(
      key: 'user_first_name',
      value: user['firstName']?.toString() ?? '',
    );
    await storage.write(
      key: 'user_last_name',
      value: user['lastName']?.toString() ?? '',
    );
    await storage.write(
      key: 'user_role',
      value: user['role']?.toString() ?? '',
    );
  }

  Future<void> _clearStorage() async {
    // Drop any in-memory data cached for the session being torn down.
    DashboardScreen.clearCache();
    YearGroupService.clearCache();
    await storage.delete(key: 'access_token');
    await storage.delete(key: 'refresh_token');
    await storage.delete(key: 'user_data');
    await storage.delete(key: 'user_id');
    await storage.delete(key: 'user_email');
    await storage.delete(key: 'user_first_name');
    await storage.delete(key: 'user_last_name');
    await storage.delete(key: 'user_role');
  }

  Future<bool> isLoggedIn() async {
    final accessToken = await storage.read(key: 'access_token');

    // No access token at all
    if (accessToken == null) {
      return false;
    }

    // For web session auth, just check if access token exists
    if (kIsWeb) {
      final authType = await storage.read(key: 'auth_type');
      if (authType == 'web_session') {
        return true;
      }
    }

    // For JWT auth, verify refresh token also exists
    // If access token exists but refresh token is missing, it means the session is invalid
    final refreshToken = await storage.read(key: 'refresh_token');
    if (refreshToken == null) {
      // Clear invalid session
      debugPrint(
        'Access token exists but refresh token is missing - clearing invalid session',
      );
      await _clearStorage();
      return false;
    }

    return true;
  }

  Future<Map<String, dynamic>?> getCachedUser() async {
    final userData = await storage.read(key: 'user_data');
    if (userData != null) {
      return jsonDecode(userData);
    }
    return null;
  }

  Future<String?> getAccessToken() async {
    return await storage.read(key: 'access_token');
  }

  Future<String?> getRefreshToken() async {
    return await storage.read(key: 'refresh_token');
  }

  /// Store credentials for biometric login
  Future<void> storeBiometricCredentials(String email, String password) async {
    try {
      await storage.write(key: 'biometric_email', value: email);
      await storage.write(key: 'biometric_password', value: password);
      await storage.write(key: 'biometric_enabled', value: 'true');
      debugPrint('Biometric credentials stored');
    } catch (e) {
      debugPrint('Error storing biometric credentials: $e');
      rethrow;
    }
  }

  /// Retrieve stored credentials for biometric login
  Future<Map<String, String>?> getBiometricCredentials() async {
    try {
      final email = await storage.read(key: 'biometric_email');
      final password = await storage.read(key: 'biometric_password');

      if (email != null && password != null) {
        return {'email': email, 'password': password};
      }
      return null;
    } catch (e) {
      debugPrint('Error retrieving biometric credentials: $e');
      return null;
    }
  }

  /// Check if biometric login is enabled
  Future<bool> isBiometricLoginEnabled() async {
    try {
      final enabled = await storage.read(key: 'biometric_enabled');
      return enabled == 'true';
    } catch (e) {
      debugPrint('Error checking biometric login status: $e');
      return false;
    }
  }

  /// Clear biometric login data
  Future<void> clearBiometricLogin() async {
    try {
      await storage.delete(key: 'biometric_email');
      await storage.delete(key: 'biometric_password');
      await storage.delete(key: 'biometric_enabled');
      debugPrint('Biometric login data cleared');
    } catch (e) {
      debugPrint('Error clearing biometric login: $e');
      rethrow;
    }
  }

  /// Request password reset via email
  Future<Map<String, dynamic>> requestPasswordReset(String email) async {
    try {
      final url = '${ApiConfig.baseUrl}/api/auth/forgot-password';
      ApiLogger.logRequest(
        url,
        headers: {'Content-Type': 'application/json'},
        body: {'email': email},
      );
      final response = await http.post(
        Uri.parse(url),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'email': email}),
      );
      ApiLogger.logResponse(response.statusCode, body: response.body);

      if (response.statusCode == 200 || response.statusCode == 201) {
        final data = jsonDecode(response.body);
        return {
          'success': true,
          'message': data['message'] ??
              'Password reset link sent to your email. Please check your inbox.',
        };
      } else if (response.statusCode == 404) {
        return {
          'success': false,
          'message': 'Email not found. Please check and try again.',
        };
      } else {
        final error = jsonDecode(response.body);
        return {
          'success': false,
          'message': error['message'] ?? 'Failed to send password reset link',
        };
      }
    } catch (e) {
      debugPrint('Password reset request error: $e');
      return {
        'success': false,
        'message': 'Network error. Please check your connection and try again.',
      };
    }
  }

  /// Reset password using token
  Future<Map<String, dynamic>> resetPasswordWithToken({
    required String token,
    required String newPassword,
  }) async {
    try {
      final url = '${ApiConfig.baseUrl}/api/auth/reset-password';
      ApiLogger.logRequest(
        url,
        headers: {'Content-Type': 'application/json'},
        body: {'token': token, 'newPassword': '***'},
      );
      final response = await http.post(
        Uri.parse(url),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'token': token, 'newPassword': newPassword}),
      );
      ApiLogger.logResponse(response.statusCode, body: response.body);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        return {
          'success': true,
          'message': data['message'] ??
              'Password reset successfully. Please log in with your new password.',
        };
      } else if (response.statusCode == 400) {
        final error = jsonDecode(response.body);
        return {
          'success': false,
          'message': error['message'] ??
              'Invalid or expired reset link. Please request a new one.',
        };
      } else {
        final error = jsonDecode(response.body);
        return {
          'success': false,
          'message': error['message'] ?? 'Failed to reset password',
        };
      }
    } catch (e) {
      debugPrint('Password reset error: $e');
      return {'success': false, 'message': 'Network error. Please try again.'};
    }
  }

  /// Request magic link for passwordless login
  Future<Map<String, dynamic>> requestMagicLinkLogin(String email) async {
    try {
      final url = '${ApiConfig.baseUrl}/api/auth/magic-link/request';
      ApiLogger.logRequest(
        url,
        headers: {'Content-Type': 'application/json'},
        body: {'email': email},
      );
      final response = await http.post(
        Uri.parse(url),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'email': email}),
      );
      ApiLogger.logResponse(response.statusCode, body: response.body);

      if (response.statusCode == 200 || response.statusCode == 201) {
        final data = jsonDecode(response.body);
        return {
          'success': true,
          'message': data['message'] ??
              'Magic link sent to your email. Click the link to log in.',
        };
      } else if (response.statusCode == 404) {
        return {
          'success': false,
          'message': 'Email not found. Please check and try again.',
        };
      } else {
        final error = jsonDecode(response.body);
        return {
          'success': false,
          'message': error['message'] ?? 'Failed to send magic link',
        };
      }
    } catch (e) {
      debugPrint('Magic link request error: $e');
      return {'success': false, 'message': 'Network error. Please try again.'};
    }
  }

  /// Verify magic link token and set password
  Future<Map<String, dynamic>> setPasswordWithMagicLink({
    required String token,
    required String password,
  }) async {
    try {
      final url = '${ApiConfig.baseUrl}/api/auth/magic-link/set-password';
      ApiLogger.logRequest(
        url,
        headers: {'Content-Type': 'application/json'},
        body: {'token': token, 'password': '***'},
      );
      final response = await http.post(
        Uri.parse(url),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'token': token, 'password': password}),
      );
      ApiLogger.logResponse(response.statusCode, body: response.body);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['accessToken'] != null && data['refreshToken'] != null) {
          await _storeTokens(data['accessToken'], data['refreshToken']);
          if (data['user'] != null) {
            await _storeUser(data['user']);
          }
        }
        return {
          'success': true,
          'message': data['message'] ??
              'Password set successfully. You are now logged in.',
          'user': data['user'],
        };
      } else if (response.statusCode == 400) {
        return {
          'success': false,
          'message': 'Invalid or expired magic link. Please request a new one.',
        };
      } else {
        final error = jsonDecode(response.body);
        return {
          'success': false,
          'message': error['message'] ?? 'Failed to set password',
        };
      }
    } catch (e) {
      debugPrint('Set password with magic link error: $e');
      return {'success': false, 'message': 'Network error. Please try again.'};
    }
  }
}
