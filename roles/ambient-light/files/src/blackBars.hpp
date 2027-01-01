#pragma once
#include <chrono>
#include <cstdint>

#include "picture.hpp"

using Clock = std::chrono::steady_clock;

/// @brief The black edges of a film whose shape is not the screen's, in pixels of `Picture`.
struct Bars {
  uint32_t rows = 0U;    // At the top, and as many at the bottom.
  uint32_t columns = 0U; // At the left, and as many at the right.

  bool operator==(const Bars&) const = default;
};

/// @brief Finds the black bars, so that the LEDs follow the film rather than the bars.
/// @details Bars count once both opposite edges are black, and for as long as one of them is:
/// subtitles or a player's controls in one bar leave them standing.
class BlackBars final {
public:
  /// @brief How long an edge has to look different before the bars change.
  static constexpr std::chrono::milliseconds settling{ 500 };

  /// @brief Looks at the next picture.
  /// @return The bars that hold now.
  Bars onPicture(const Picture& picture, Clock::time_point now);

private:
  Bars current;
  Bars candidate;
  Clock::time_point candidateSince;
};
