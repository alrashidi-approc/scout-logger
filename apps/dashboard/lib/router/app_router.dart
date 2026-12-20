import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../screens/access_denied_screen.dart';
import '../screens/admin_notifications_screen.dart';
import '../screens/admin_users_screen.dart';
import '../screens/alerts_screen.dart';
import '../screens/shared_detail_screen.dart';
import '../screens/link_fallback_screen.dart';
import '../screens/auth_screen.dart';
import '../screens/enhanced_event_detail_screen.dart';
import '../screens/event_detail_screen.dart';
import '../screens/events_screen.dart';
import '../screens/friction_screen.dart';
import '../screens/advanced_search_screen.dart';
import '../screens/issue_detail_screen.dart';
import '../screens/issues_screen.dart';
import '../screens/analytics_screen.dart';
import '../screens/geo_screen.dart';
import '../screens/overview_screen.dart';
import '../screens/reports_screen.dart';
import '../screens/dashboard_logs_screen.dart';
import '../screens/project_notifications_screen.dart';
import '../screens/health_check_screen.dart';
import '../screens/onboarding_screen.dart';
import '../screens/problems_screen.dart';
import '../screens/project_settings_screen.dart';
import '../screens/projects_screen.dart';
import '../screens/waf_rejects_screen.dart';
import '../screens/api_hits_screen.dart';
import '../screens/session_detail_screen.dart';
import '../screens/triage_screen.dart';
import '../screens/sessions_screen.dart';
import '../screens/device_detail_screen.dart';
import '../screens/devices_screen.dart';
import '../screens/user_detail_screen.dart';
import '../screens/users_screen.dart';
import '../screens/hubs/activity_hub_screen.dart';
import '../screens/hubs/insights_hub_screen.dart';
import '../screens/hubs/issues_hub_screen.dart';
import '../screens/hubs/uptime_hub_screen.dart';
import '../services/auth_service.dart';
import '../services/period_state.dart';
import '../services/project_access_service.dart';
import '../utils/date_range.dart';
import '../utils/issue_view.dart';
import '../widgets/shell.dart';
import 'auth_redirect.dart';
import 'scout_page.dart';


String _projectHubRedirect(
  GoRouterState state,
  String hub, {
  String? tab,
}) {
  final q = Map<String, String>.from(state.uri.queryParameters);
  if (tab != null) q['tab'] = tab;
  final id = state.pathParameters['projectId'];
  return Uri(path: '/p/$id/$hub', queryParameters: q.isEmpty ? null : q).toString();
}

GoRouter createRouter() {
  final auth = AuthService.instance;
  final access = ProjectAccessService.instance;
  return GoRouter(
    initialLocation: '/projects',
    refreshListenable: Listenable.merge([auth, access]),
    errorBuilder: (context, state) => Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Page not found', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                Text(
                  state.uri.path,
                  style: const TextStyle(color: Colors.black54),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => GoRouter.of(context).go('/projects'),
                  child: const Text('Home / Projects'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
    redirect: (context, state) {
      final pid = state.pathParameters['projectId'] ??
          (state.matchedLocation.startsWith('/access-denied')
              ? state.uri.queryParameters['project']
              : null);
      if (auth.isReady && auth.isLoggedIn && pid != null && !access.isResolved(pid)) {
        unawaited(access.ensureAccess(pid));
      }
      return resolveAuthRedirect(
        matchedLocation: state.matchedLocation,
        uri: state.uri,
        pathParameters: state.pathParameters,
        authReady: auth.isReady,
        loggedIn: auth.isLoggedIn,
        isAdmin: auth.isAdmin,
        isPlatformOwner: auth.isPlatformOwner,
        accessResolved: access.isResolved,
        canAccess: access.canAccess,
        canManageNotifications: access.canManageNotifications,
      );
    },
    routes: [
      GoRoute(
        path: '/login',
        pageBuilder: (c, s) => scoutPage(s, const LoginScreen()),
      ),
      GoRoute(
        path: '/signup',
        pageBuilder: (c, s) => scoutPage(s, const SignupScreen()),
      ),
      GoRoute(
        path: '/verify-email',
        pageBuilder: (c, s) => scoutPage(
          s,
          VerifyEmailScreen(
            email: s.uri.queryParameters['email'],
            token: s.uri.queryParameters['token'],
          ),
        ),
      ),
      GoRoute(
        path: '/access-denied',
        pageBuilder: (c, s) => scoutPage(
          s,
          AccessDeniedScreen(
            projectId: s.uri.queryParameters['project'],
            reason: s.uri.queryParameters['reason'],
          ),
        ),
      ),
      GoRoute(
        path: '/link-unavailable',
        pageBuilder: (c, s) => scoutPage(s, LinkFallbackScreen(message: s.uri.queryParameters['message'])),
      ),
      GoRoute(
        path: '/share/:token',
        pageBuilder: (c, s) => scoutPage(s, SharedDetailScreen(token: s.pathParameters['token']!)),
      ),
      GoRoute(
        path: '/projects',
        pageBuilder: (c, s) => scoutPage(s, const DashboardShell(projectId: null, child: ProjectsScreen())),
      ),
      GoRoute(
        path: '/alerts',
        pageBuilder: (c, s) => scoutPage(s, const DashboardShell(projectId: null, child: AlertsScreen())),
      ),
      GoRoute(
        path: '/admin/users',
        pageBuilder: (c, s) => scoutPage(s, const DashboardShell(projectId: null, child: AdminUsersScreen())),
      ),
      GoRoute(
        path: '/admin/notifications',
        pageBuilder: (c, s) => scoutPage(s, const DashboardShell(projectId: null, child: AdminNotificationsScreen())),
      ),
      ShellRoute(
        builder: (context, state, child) {
          final id = state.pathParameters['projectId'];
          return DashboardShell(projectId: id, child: child);
        },
        routes: [
          GoRoute(
            path: '/p/:projectId',
            pageBuilder: (c, s) => scoutPage(
              s,
              OverviewScreen(
                projectId: s.pathParameters['projectId']!,
                initialPeriod: PeriodState.instance.resolve(s.uri.queryParameters),
              ),
            ),
          ),
          GoRoute(
            path: '/p/:projectId/stats',
            redirect: (_, state) {
              final q = state.uri.queryParameters;
              final period = PeriodFilter.parse(q, defaultDays: 1);
              return Uri(path: '/p/${state.pathParameters['projectId']}', queryParameters: period.toQuery()).toString();
            },
          ),
          GoRoute(
            path: '/p/:projectId/overview',
            redirect: (_, state) {
              final q = state.uri.queryParameters;
              return Uri(
                path: '/p/${state.pathParameters['projectId']}',
                queryParameters: q.isEmpty ? null : q,
              ).toString();
            },
          ),
          GoRoute(
            path: '/p/:projectId/geography',
            redirect: (c, s) => _projectHubRedirect(s, 'insights', tab: 'where'),
          ),
          GoRoute(
            path: '/p/:projectId/alerts',
            redirect: (_, state) => '/alerts',
          ),
          GoRoute(
            path: '/p/:projectId/users/:userId',
            pageBuilder: (c, s) => scoutPage(
              s,
              UserDetailScreen(
                projectId: s.pathParameters['projectId']!,
                userId: Uri.decodeComponent(s.pathParameters['userId']!),
              ),
            ),
          ),
          GoRoute(
            path: '/p/:projectId/users',
            redirect: (c, s) => _projectHubRedirect(s, 'activity', tab: 'users'),
          ),
          GoRoute(
            path: '/p/:projectId/devices/:installId',
            pageBuilder: (c, s) => scoutPage(
              s,
              DeviceDetailScreen(
                projectId: s.pathParameters['projectId']!,
                installId: Uri.decodeComponent(s.pathParameters['installId']!),
              ),
            ),
          ),
          GoRoute(
            path: '/p/:projectId/devices',
            redirect: (c, s) => _projectHubRedirect(s, 'activity', tab: 'devices'),
          ),
          GoRoute(
            path: '/p/:projectId/friction',
            redirect: (c, s) => _projectHubRedirect(s, 'issues', tab: 'friction'),
          ),
          GoRoute(
            path: '/p/:projectId/sessions/:sessionId',
            pageBuilder: (c, s) => scoutPage(
              s,
              SessionDetailScreen(
                projectId: s.pathParameters['projectId']!,
                sessionId: s.pathParameters['sessionId']!,
              ),
            ),
          ),
          GoRoute(
            path: '/p/:projectId/sessions',
            redirect: (c, s) => _projectHubRedirect(s, 'activity', tab: 'sessions'),
          ),
          GoRoute(
            path: '/p/:projectId/activity',
            pageBuilder: (c, s) {
              final q = s.uri.queryParameters;
              return scoutPage(
                s,
                ActivityHubScreen(
                  projectId: s.pathParameters['projectId']!,
                  initialTab: q['tab'] == 'search' ? 'events' : q['tab'],
                  initialPeriod: PeriodState.instance.resolve(q),
                  eventsQuery: q,
                  openAdvanced: q['tab'] == 'search' || q['advanced'] == '1',
                ),
              );
            },
          ),
          GoRoute(
            path: '/p/:projectId/insights',
            pageBuilder: (c, s) {
              final q = s.uri.queryParameters;
              return scoutPage(
                s,
                InsightsHubScreen(
                  projectId: s.pathParameters['projectId']!,
                  initialTab: q['tab'],
                  initialPeriod: PeriodState.instance.resolve(q),
                ),
              );
            },
          ),
          GoRoute(
            path: '/p/:projectId/uptime',
            pageBuilder: (c, s) =>
                scoutPage(s, UptimeHubScreen(projectId: s.pathParameters['projectId']!)),
          ),
          GoRoute(
            path: '/p/:projectId/analytics',
            redirect: (c, s) => _projectHubRedirect(s, 'insights', tab: 'usage'),
          ),
          GoRoute(
            path: '/p/:projectId/triage',
            redirect: (c, s) => _projectHubRedirect(s, 'issues', tab: 'attention'),
          ),
          GoRoute(
            path: '/p/:projectId/issues',
            pageBuilder: (c, s) {
              final q = s.uri.queryParameters;
              return scoutPage(
                s,
                IssuesHubScreen(
                  projectId: s.pathParameters['projectId']!,
                  initialTab: q['tab'],
                  initialPeriod: PeriodState.instance.resolve(q),
                  issuesQuery: q,
                ),
              );
            },
            routes: [
              GoRoute(
                path: ':issueId',
                pageBuilder: (c, s) => scoutPage(
                  s,
                  IssueDetailScreen(
                    projectId: s.pathParameters['projectId']!,
                    issueId: s.pathParameters['issueId']!,
                  ),
                ),
              ),
            ],
          ),
          GoRoute(
            path: '/p/:projectId/events/:eventId/enhanced',
            pageBuilder: (c, s) {
              final extra = s.extra;
              final initial = extra is Map<String, dynamic> ? extra : null;
              return scoutPage(
                s,
                EnhancedEventDetailScreen(
                  projectId: s.pathParameters['projectId']!,
                  eventId: s.pathParameters['eventId']!,
                  initialEvent: initial,
                ),
              );
            },
          ),
          GoRoute(
            path: '/p/:projectId/events/:eventId',
            pageBuilder: (c, s) => scoutPage(
              s,
              EventDetailScreen(
                projectId: s.pathParameters['projectId']!,
                eventId: s.pathParameters['eventId']!,
              ),
            ),
          ),
          GoRoute(
            path: '/p/:projectId/events',
            redirect: (c, s) => _projectHubRedirect(s, 'activity', tab: 'events'),
          ),
          GoRoute(
            path: '/p/:projectId/geo',
            redirect: (c, s) => _projectHubRedirect(s, 'insights', tab: 'where'),
          ),
          GoRoute(
            path: '/p/:projectId/waf',
            redirect: (c, s) => _projectHubRedirect(s, 'insights', tab: 'api'),
          ),
          GoRoute(
            path: '/p/:projectId/api-hits',
            redirect: (c, s) => _projectHubRedirect(s, 'insights', tab: 'api'),
          ),
          GoRoute(
            path: '/p/:projectId/search',
            redirect: (c, s) {
              final q = Map<String, String>.from(s.uri.queryParameters);
              q['tab'] = 'events';
              q['advanced'] = '1';
              return Uri(
                path: '/p/${s.pathParameters['projectId']}/activity',
                queryParameters: q,
              ).toString();
            },
          ),
          GoRoute(
            path: '/p/:projectId/logs',
            redirect: (c, s) => _projectHubRedirect(s, 'settings', tab: 'labs'),
          ),
          GoRoute(
            path: '/p/:projectId/problems',
            redirect: (c, s) => _projectHubRedirect(s, 'settings', tab: 'labs'),
          ),
          GoRoute(
            path: '/p/:projectId/labs',
            redirect: (c, s) => _projectHubRedirect(s, 'settings', tab: 'labs'),
          ),
          GoRoute(
            path: '/p/:projectId/labs/logs',
            pageBuilder: (c, s) =>
                scoutPage(s, DashboardLogsScreen(projectId: s.pathParameters['projectId']!)),
          ),
          GoRoute(
            path: '/p/:projectId/labs/problems',
            pageBuilder: (c, s) =>
                scoutPage(s, ProblemsScreen(projectId: s.pathParameters['projectId']!)),
          ),
          GoRoute(
            path: '/p/:projectId/labs/onboarding',
            pageBuilder: (c, s) =>
                scoutPage(s, OnboardingScreen(projectId: s.pathParameters['projectId']!)),
          ),
          GoRoute(
            path: '/p/:projectId/reports',
            redirect: (c, s) => _projectHubRedirect(s, 'insights', tab: 'reports'),
          ),
          GoRoute(
            path: '/p/:projectId/health-check',
            redirect: (c, s) => _projectHubRedirect(s, 'uptime'),
          ),
          GoRoute(
            path: '/p/:projectId/health',
            redirect: (c, s) => _projectHubRedirect(s, 'uptime'),
          ),
          GoRoute(
            path: '/p/:projectId/settings',
            pageBuilder: (c, s) => scoutPage(
              s,
              ProjectSettingsScreen(
                projectId: s.pathParameters['projectId']!,
                initialTab: s.uri.queryParameters['tab'],
                expectedMethod: s.uri.queryParameters['expectedMethod'],
                expectedPath: s.uri.queryParameters['expectedPath'],
                expectedStatus: s.uri.queryParameters['expectedStatus'],
                expectedTimeout: s.uri.queryParameters['expectedTimeout'] == '1',
              ),
            ),
          ),
          GoRoute(
            path: '/p/:projectId/notifications',
            redirect: (c, s) => _projectHubRedirect(s, 'settings', tab: 'notifications'),
          ),
          // Keep direct notifications screen reachable after settings tab lands (T-11 chips use push).
          GoRoute(
            path: '/p/:projectId/notifications/manage',
            pageBuilder: (c, s) =>
                scoutPage(s, ProjectNotificationsScreen(projectId: s.pathParameters['projectId']!)),
          ),
        ],
      ),
    ],
  );
}
