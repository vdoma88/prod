#pragma once
#include <cstdint>
#include <optional>

namespace flame {
struct SampleRange {
    std::uint64_t begin;
    std::uint64_t end; // exclusive, per channel
};

class Timeline {
public:
    static constexpr std::uint32_t fps = 30;
    static constexpr std::uint32_t sample_rate = 48000;
    explicit constexpr Timeline(std::uint32_t frames) : frames_(frames) {}

    [[nodiscard]] constexpr std::optional<SampleRange>
    range(std::uint32_t frame) const {
        if (frame >= frames_) return std::nullopt;
        return SampleRange{boundary(frame), boundary(frame + 1)};
    }

    [[nodiscard]] constexpr std::uint64_t samples() const {
        return boundary(frames_);
    }

private:
    static constexpr std::uint64_t boundary(std::uint32_t frame) {
        return std::uint64_t{frame} * sample_rate / fps;
    }
    std::uint32_t frames_;
};
} // namespace flame
