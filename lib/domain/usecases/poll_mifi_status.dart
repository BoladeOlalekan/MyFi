import '../../data/repositories/mifi_repository.dart';
import '../../domain/entities/mifi_profile.dart';
import '../../domain/entities/mifi_status.dart';

/// Polls a saved MiFi profile for live battery, signal, traffic, and client count.
class PollMiFiStatus {
  const PollMiFiStatus(this._mifiRepository);

  final MiFiRepository _mifiRepository;

  Future<MiFiStatus> call(MiFiProfile profile) {
    return _mifiRepository.fetchStatus(profile);
  }
}
