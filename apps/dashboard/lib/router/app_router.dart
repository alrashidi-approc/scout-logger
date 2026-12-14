import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';

import '../screens/access_denied_screen.dart';
import '../screens/admin_notifications_screen.dart';
import '../screens/admin_users_screen.dart';
import '../screens/alerts_screen.dart';
import '../screens/shared_detail_screen.dart';
import '../screens/link_fallback_screen.dart';
import '../screens/auth_screen.dart';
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
import '../services/auth_service.dart';
import '../services/project_access_service.dart';
import '../utils/date_range.dart';
import '../utils/issue_view.dart';
import '../widgets/shell.dart';
import 'scout_page.dart';

GoRouter createRouter() {
  final auth = AuthService.instance;
  final access = ProjectAccessService.instance;
  return GoRouter(
    initialLocation: '/projects',
    refreshListenable: Listenable.merge([auth, access]),
    redirect: (context, state) {
      final loc = state.matchedLocation;
      final public = loc.startsWith('/login') ||
          loc.startsWith('/signup') ||
          loc.startsWith('/verify-email') ||
          loc.startsWith('/share/') ||
          loc.startsWith('/access-denied') ||
          loc.startsWith('/link-unavailable');
      if (!auth.isReady) return null;
      if (!auth.isLoggedIn && !public) {
        final dest = '${state.uri.path}${state.uri.hasQuery ? '?${state.uri.query}' : ''}';
        if (dest.isNotEmpty && dest != '/login') {
          return '/login?from=${Uri.encodeComponent(dest)}';
        }
        return '/login';
      }
      if (auth.isLoggedIn && (loc.startsWith('/login') || loc.startsWith('/signup') || loc.startsWith('/verify-email'))) {
        final from = state.uri.queryParameters['from'];
        if (from != null && from.startsWith('/') && !from.startsWith('/login')) return from;
        return '/projects';
      }
      if (loc.startsWith('/admin/users') && !auth.isAdmin) return '/projects';
      if (loc.startsWith('/admin/notifications') && !auth.isPlatformOwner) return '/projects';

      final pid = state.pathParameters['projectId'];
      if (pid != null && auth.isLoggedIn && access.loaded) {
        if (!access.canAccess(pid)) {
          return '/access-denied?project=${Uri.encodeComponent(pid)}';
        }
        if (loc.contains('/notifications') && !access.canManageNotifications(pid)) {
          return '/access-denied?project=${Uri.encodeComponent(pid)}&reason=role';
        }
      }
      return null;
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
                initialPeriod: PeriodFilter.parse(s.uri.queryParameters, defaultDays: 1),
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
            path: '/p/:projectId/users',
            pageBuilder: (c, s) => scoutPage(
              s,
              UsersScreen(
                projectId: s.pathParameters['projectId']!,
                initialPeriod: PeriodFilter.parse(s.uri.queryParameters, defaultDays: 7),
                initialQuery: s.uri.queryParameters['q'],
              ),
            ),
            routes: [
              GoRoute(
                path: ':userId',
                pageBuilder: (c, s) => scoutPage(
                  s,
                  UserDetailScreen(
                    projectId: s.pathParameters['projectId']!,
                    userId: Uri.decodeComponent(s.pathParameters['userId']!),
                  ),
                ),
              ),
            ],
          ),
          GoRoute(
            path: '/p/:projectId/devices',
            pageBuilder: (c, s) => scoutPage(
              s,
              DevicesScreen(
                projectId: s.pathParameters['projectId']!,
                initialPeriod: PeriodFilter.parse(s.uri.queryParameters, defaultDays: 7),
                initialQuery: s.uri.queryParameters['q'],
              ),
            ),
            routes: [
              GoRoute(
                path: ':installId',
                pageBuilder: (c, s) => scoutPage(
                  s,
                  DeviceDetailScreen(
                    projectId: s.pathParameters['projectId']!,
                    installId: Uri.decodeComponent(s.pathParameters['installId']!),
                  ),
                ),
              ),
            ],
          ),
          GoRoute(
            path: '/p/:projectId/friction',
            pageBuilder: (c, s) => scoutPage(
              s,
              FrictionScreen(
                projectId: s.pathParameters['projectId']!,
                initialPeriod: PeriodFilter.parse(s.uri.queryParameters),
              ),
            ),
          ),
          GoRoute(
            path: '/p/:projectId/sessions',
            pageBuilder: (c, s) => scoutPage(
              s,
              SessionsScreen(
                projectId: s.pathParameters['projectId']!,
                initialPeriod: PeriodFilter.parse(s.uri.queryParameters),
                frictionOnly: s.uri.queryParameters['friction'] == '1',
              ),
            ),
            routes: [
              GoRoute(
                path: ':sessionId',
                pageBuilder: (c, s) => scoutPage(
                  s,
                  SessionDetailScreen(
                    projectId: s.pathParameters['projectId']!,
                    sessionId: s.pathParameters['sessionId']!,
                  ),
                ),
              ),
            ],
          ),
          GoRoute(
            path: '/p/:projectId/analytics',
            pageBuilder: (c, s) => scoutPage(
              s,
              AnalyticsScreen(
                projectId: s.pathParameters['projectId']!,
                initialTab: s.uri.queryParameters['tab'],
                initialPeriod: PeriodFilter.parse(s.uri.queryParameters, defaultDays: 30),
              ),
            ),
            routes: [
              GoRoute(
                path: 'sessions/:sessionId',
                pageBuilder: (c, s) => scoutPage(
                  s,
                  SessionDetailScreen(
                    projectId: s.pathParameters['projectId']!,
                    sessionId: s.pathParameters['sessionId']!,
                  ),
                ),
              ),
            ],
          ),
          GoRoute(
            path: '/p/:projectId/triage',
            pageBuilder: (c, s) => scoutPage(s, TriageScreen(projectId: s.pathParameters['projectId']!)),
          ),
          GoRoute(
            path: '/p/:projectId/issues',
            pageBuilder: (c, s) {
              final q = s.uri.queryParameters;
              return scoutPage(
                s,
                IssuesScreen(
                  projectId: s.pathParameters['projectId']!,
                  initialType: q['type'],
                  initialStatus: q['status'],
                  initialPeriod: PeriodFilter.parseOptional(q) ?? const PeriodFilter.days(30),
                  initialQuery: q['q'],
                  initialEnvironment: q['environment'],
                  initialAppVersion: q['appVersion'],
                  initialDeviceName: q['device'] ?? q['deviceName'],
                  initialHideNoise: issuesHideNoiseFromQuery(q),
                  initialByPriority: q['sort'] == 'priority',
                  initialFirstRelease: q['firstRelease'],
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
            path: '/p/:projectId/events',
            pageBuilder: (c, s) {
              final q = s.uri.queryParameters;
              return scoutPage(
                s,
                EventsScreen(
                  projectId: s.pathParameters['projectId']!,
                  initialType: q['type'],
                  initialLevel: q['level'],
                  initialCategory: q['category'],
                  initialPeriod: PeriodFilter.parseOptional(q) ?? const PeriodFilter.days(30),
                  initialQuery: q['q'],
                  initialCountry: q['country'],
                  initialEnvironment: q['environment'],
                  initialAppVersion: q['appVersion'],
                  initialDeviceName: q['device'] ?? q['deviceName'],
                  initialOffset: int.tryParse(q['offset'] ?? '') ?? 0,
                  initialView: q['view'] ?? 'focus',
                  initialGroupKey: q['group'] ?? q['groupKey'],
                ),
              );
            },
            routes: [
              GoRoute(
                path: ':eventId',
                pageBuilder: (c, s) => scoutPage(
                  s,
                  EventDetailScreen(
                    projectId: s.pathParameters['projectId']!,
                    eventId: s.pathParameters['eventId']!,
                  ),
                ),
              ),
            ],
          ),
          GoRoute(
            path: '/p/:projectId/geo',
            pageBuilder: (c, s) => scoutPage(
              s,
              GeoScreen(
                projectId: s.pathParameters['projectId']!,
                initialPeriod: PeriodFilter.parse(s.uri.queryParameters),
              ),
            ),
          ),
          GoRoute(
            path: '/p/:projectId/waf',
            pageBuilder: (c, s) {
              final q = s.uri.queryParameters;
              return scoutPage(
                s,
                WafRejectsScreen(
                  projectId: s.pathParameters['projectId']!,
                  initialPeriod: PeriodFilter.parseOptional(q) ?? const PeriodFilter.days(7),
                  initialQuery: q['q'],
                  initialEnvironment: q['environment'],
                  initialAppVersion: q['appVersion'],
                ),
              );
            },
          ),
          GoRoute(
            path: '/p/:projectId/api-hits',
            pageBuilder: (c, s) => scoutPage(
              s,
              ApiHitsScreen(
                projectId: s.pathParameters['projectId']!,
                initialPeriod: PeriodFilter.parseOptional(s.uri.queryParameters),
                initialEndpoint: s.uri.queryParameters['endpoint'],
              ),
            ),
          ),
          GoRoute(
            path: '/p/:projectId/search',
            pageBuilder: (c, s) {
              final q = s.uri.queryParameters;
              return scoutPage(
                s,
                AdvancedSearchScreen(
                  projectId: s.pathParameters['projectId']!,
                  initialPeriod: PeriodFilter.parseOptional(q) ?? const PeriodFilter.days(7),
                  initialQuery: q['q'],
                ),
              );
            },
          ),
          GoRoute(
            path: '/p/:projectId/logs',
            pageBuilder: (c, s) => scoutPage(s, DashboardLogsScreen(projectId: s.pathParameters['projectId']!)),
          ),
          GoRoute(
            path: '/p/:projectId/problems',
            pageBuilder: (c, s) => scoutPage(s, ProblemsScreen(projectId: s.pathParameters['projectId']!)),
          ),
          GoRoute(
            path: '/p/:projectId/reports',
            pageBuilder: (c, s) => scoutPage(
              s,
              ReportsScreen(
                projectId: s.pathParameters['projectId']!,
                initialPeriod: PeriodFilter.parse(s.uri.queryParameters, defaultDays: 30),
              ),
            ),
          ),
          GoRoute(
            path: '/p/:projectId/health-check',
            pageBuilder: (c, s) => scoutPage(s, HealthCheckScreen(projectId: s.pathParameters['projectId']!)),
          ),
          // Alias for older Slack / email links that used /health.
          GoRoute(
            path: '/p/:projectId/health',
            redirect: (c, s) => '/p/${s.pathParameters['projectId']}/health-check',
          ),
          GoRoute(
            path: '/p/:projectId/settings',
            pageBuilder: (c, s) => scoutPage(s, ProjectSettingsScreen(projectId: s.pathParameters['projectId']!)),
          ),
          GoRoute(
            path: '/p/:projectId/notifications',
            pageBuilder: (c, s) => scoutPage(s, ProjectNotificationsScreen(projectId: s.pathParameters['projectId']!)),
          ),
        ],
      ),
    ],
  );
}
