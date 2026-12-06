import 'dashcam.dart';
import 'probe.dart';
import 'profiles.dart';
import 'settings.dart';

/// The frame source monitoring will use, and a sentence saying what it is.
class DashcamSetup {
  const DashcamSetup({required this.adapter, required this.description, this.report});
  final DashcamAdapter adapter;
  final String description;
  final ProbeReport? report;
}

/// Profile value that means "do not look for a dashcam at all".
const phoneCameraOnly = 'phone-camera';

/// Turns the settings into a frame source. With profile `auto` it looks for a
/// dashcam on the network first. [phoneCamera] is passed only when the user
/// allowed the phone's own camera as a fallback.
Future<DashcamSetup> setUpDashcam({
  required AppSettings settings,
  required ProfileSet profiles,
  required DashcamTransport transport,
  String? gateway,
  DashcamAdapter? phoneCamera,
}) async {
  final overrides = DashcamTarget(
    host: settings.dashcamHost.trim(),
    cmdPort: settings.cmdPort,
    streamPort: settings.streamPort,
    rtspPort: settings.rtspPort,
  );
  DashcamAdapter? dashcam;
  ProbeReport? report;
  String description;

  if (settings.profile == phoneCameraOnly) {
    if (phoneCamera == null) throw StateError('The phone camera is not available on this device.');
    return DashcamSetup(adapter: phoneCamera, description: 'Using the phone camera.');
  }
  if (settings.profile == 'auto') {
    report = await DashcamProber(profiles: profiles, transport: transport).run(
      hosts: DashcamProber.candidateHosts(profiles: profiles, userHost: overrides.host, gateway: gateway),
      overrides: overrides,
      gateway: gateway,
    );
    final choice = report.choice;
    final found = choice == null ? null : profiles.byId(choice.profileId);
    if (report.framesOk && choice != null && found != null) {
      dashcam = ProfileAdapter(profile: found, target: choice.target, transport: transport);
      description = 'Dashcam: ${found.name} at ${choice.host} (${report.sourceType}).';
    } else {
      description = report.verdict;
    }
  } else {
    final chosen = profiles.byId(settings.profile);
    if (chosen == null) throw StateError('Unknown dashcam profile "${settings.profile}".');
    if (overrides.host.isEmpty) throw StateError('Enter the dashcam address, or set the dashcam type to Auto.');
    dashcam = ProfileAdapter(profile: chosen, target: overrides, transport: transport);
    description = 'Dashcam: ${chosen.name} at ${overrides.host}.';
  }

  if (phoneCamera != null) {
    return DashcamSetup(
      adapter: FallbackAdapter(primary: dashcam, fallback: phoneCamera),
      description: dashcam == null ? '$description Using the phone camera instead.' : description,
      report: report,
    );
  }
  if (dashcam == null) {
    throw StateError('$description Open Settings > Test this dashcam for details, '
        'or turn on the phone camera fallback.');
  }
  return DashcamSetup(adapter: dashcam, description: description, report: report);
}
