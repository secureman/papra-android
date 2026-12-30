import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/local/local_api_client.dart';
import '../../core/network/api_client.dart';
import 'auth_state.dart';

final authStateProvider = NotifierProvider<AuthController, AuthState>(AuthController.new);

/// Every screen talks to the on-device library through this.
final apiClientProvider = Provider<ApiClient?>((ref) => LocalApiClient());

/// The offline app has a single local library and no accounts.
class AuthController extends Notifier<AuthState> {
  @override
  AuthState build() => const AuthAuthenticated(
        baseUrl: '',
        apiKey: '',
        organizationId: 'local',
        organizationName: 'My documents',
        userEmail: '',
      );
}
