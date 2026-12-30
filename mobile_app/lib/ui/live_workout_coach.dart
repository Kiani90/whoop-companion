class LiveWorkoutCoach {
  const LiveWorkoutCoach();

  bool acceptGpsUpdate({
    required double accuracyMeters,
    required double speedMetersPerSecond,
    double? segmentMeters,
  }) {
    if (!accuracyMeters.isFinite ||
        !speedMetersPerSecond.isFinite ||
        accuracyMeters < 0 ||
        accuracyMeters > 20) {
      return false;
    }

    if (segmentMeters == null) return speedMetersPerSecond >= 0.8;
    if (!segmentMeters.isFinite || segmentMeters < 8 || segmentMeters > 100) {
      return false;
    }
    if (speedMetersPerSecond >= 0.8) return true;
    return segmentMeters > 15 && accuracyMeters <= 12;
  }
}
