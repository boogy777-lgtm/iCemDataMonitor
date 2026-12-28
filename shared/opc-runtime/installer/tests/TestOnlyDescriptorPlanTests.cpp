// Portable pure tests. Do not start MSI, access the registry, or load a DLL.
#include "TestOnlyDescriptorPlan.h"

#include <iostream>

using namespace IcemOpcTest;
int main() {
    const State states[] = {State::absent, State::local, State::unchanged, State::unsupported};
    unsigned transitions = 0, installs = 0, repairs = 0, removals = 0, insertions = 0, skips = 0;
    for (bool installed : {false, true}) for (bool remove : {false, true})
    for (State before : states) for (State requested : states) {
        const Phase phase = Classify(installed, remove, before, requested);
        ++transitions;
        switch (phase) {
        case Phase::install:
            if (installed || remove || before != State::absent || requested != State::local) return 1;
            ++installs;
            break;
        case Phase::repair:
            if (!installed || remove || before != State::local ||
                (requested != State::local && requested != State::unchanged)) return 1;
            ++repairs;
            break;
        case Phase::remove:
            if (!installed || !remove || before != State::local || requested != State::absent) return 1;
            ++removals;
            break;
        case Phase::reject: break;
        }
        for (State was : states) for (State next : states) {
            const Row row = Plan(phase, was, next);
            if (row == Row::temporary) {
                if (phase == Phase::install && was == State::absent && next == State::local) ++insertions;
                else if (phase == Phase::remove && was == State::local && next == State::absent) ++insertions;
                else return 1;
            }
            if (row == Row::skip) {
                if (was != State::local) return 1;
                if (phase == Phase::remove && next == State::unchanged) ++skips;
                else if (phase == Phase::repair && (next == State::local || next == State::unchanged)) ++skips;
                else return 1;
            }
        }
    }
    if (transitions != 64 || installs != 1 || repairs != 2 || removals != 1 || insertions != 2 || skips != 5)
        return 1;
    std::cout << "PASS: 64 feature transitions and 1024 component plans; repair schedules no descriptor rows.\n";
    return 0;
}
