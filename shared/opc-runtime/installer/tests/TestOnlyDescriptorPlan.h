#pragma once

// TEST ONLY. These states describe the sole per-machine SharedRuntime feature.
// A repair never schedules any permission row, regardless of REINSTALLMODE.
namespace IcemOpcTest {
enum class State { absent, local, unchanged, unsupported };
enum class Phase { reject, install, repair, remove };

constexpr Phase Classify(bool installed, bool removeAll, State before, State requested) {
    if (!installed)
        return !removeAll && before == State::absent && requested == State::local
            ? Phase::install : Phase::reject;
    if (before != State::local) return Phase::reject;
    if (removeAll) return requested == State::absent ? Phase::remove : Phase::reject;
    return requested == State::local || requested == State::unchanged
        ? Phase::repair : Phase::reject;
}

enum class Row { reject, skip, temporary };

constexpr Row Plan(Phase phase, State before, State requested) {
    if (phase == Phase::install && before == State::absent && requested == State::local)
        return Row::temporary;
    if (before != State::local) return Row::reject;
    if (phase == Phase::repair && (requested == State::local || requested == State::unchanged))
        return Row::skip;
    if (phase == Phase::remove) {
        if (requested == State::absent) return Row::temporary;
        // A surviving MSI client can retain the original file component.
        if (requested == State::unchanged) return Row::skip;
    }
    return Row::reject;
}
} // namespace IcemOpcTest
