#pragma once
#include <cstdint>
#include <vector>

#include "blackBars.hpp"

/// @brief The part of the picture one LED shows; the ends are exclusive.
struct Zone {
  uint32_t firstColumn = 0U;
  uint32_t endColumn = 0U;
  uint32_t firstRow = 0U;
  uint32_t endRow = 0U;

  bool operator==(const Zone&) const = default;
};

/// @brief Where the strip runs behind the screen: up one side, along the top, down the other.
/// @details Left and right are those of somebody watching the screen.
struct LedLayout {
  uint32_t left = 0U;
  uint32_t top = 0U;
  uint32_t right = 0U;
  bool startsRight = false; // The strip starts at the bottom right, not the bottom left.

  [[nodiscard]] uint32_t getCount() const { return left + top + right; }

  /// @brief The zone of each LED, from the strip's start.
  /// @param bars The black edges to leave out.
  [[nodiscard]] std::vector<Zone> getZones(const Bars& bars) const;
};
