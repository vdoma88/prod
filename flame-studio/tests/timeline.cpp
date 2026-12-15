#include <flame/timeline.hpp>

using flame::Timeline;
static_assert(Timeline{0}.samples() == 0);
static_assert(!Timeline{0}.range(0));
static_assert(Timeline{300}.samples() == 480000);
static_assert(Timeline{2700}.samples() == 4320000);
static_assert(Timeline{300}.range(30)->begin == 48000);
static_assert(Timeline{300}.range(270)->begin == 432000);
static_assert(Timeline{3000000}.samples() == 4800000000ULL);

int main() {
    constexpr Timeline pilot{2700};
    std::uint64_t cursor = 0;
    for (std::uint32_t i = 0; i < 2700; ++i) {
        const auto interval = pilot.range(i);
        if (!interval || interval->begin != cursor) return 1;
        if (interval->end - interval->begin != 1600) return 2;
        cursor = interval->end;
    }
    if (cursor != pilot.samples() || pilot.range(2700)) return 3;
    return 0;
}
