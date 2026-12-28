#pragma once
#include <chrono>
#include <cstdint>
#include <optional>
#include <vector>

#include "buttonCode.hpp"

/// @brief What the second of two quick presses does.
struct DoubleRule {
  std::chrono::milliseconds interval{ 0 }; // Longest time between the two.
  std::vector<uint16_t> keys;              // Pressed after the button's own; none for no double press.
};

/// @brief Finds two quick presses of the same button.
class DoublePress final {
public:
  /// @brief Registers a code.
  /// @param code The button.
  /// @param rule Its double press.
  /// @param now When the code arrived.
  /// @return `true` when it completes a double press; a third press starts over.
  [[nodiscard]] bool onCode(const ButtonCode& code, const DoubleRule& rule, Clock::time_point now) {
    const bool isSecond = !rule.keys.empty() && (first == code) && ((now - firstAt) <= rule.interval);
    first = isSecond ? std::nullopt : std::optional(code);
    firstAt = now;
    return isSecond;
  }

private:
  std::optional<ButtonCode> first; // The last code, unless it completed a double press.
  Clock::time_point firstAt;
};
