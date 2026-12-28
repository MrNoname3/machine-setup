#pragma once
#include <chrono>
#include <cstdint>
#include <optional>

#include "buttonCode.hpp"

/// @brief How a button acts while it is held down.
struct HoldRule {
  std::chrono::milliseconds interval{ 0 }; // How often the remote sends a held button's code again.
  uint8_t presses = 0U;                    // Key presses per interval; 0 does not repeat.
};

/// @brief Turns the slow codes of a held button into evenly spaced key presses.
/// @details The receiver does not report a release. Each repeated code therefore pays out only one
/// interval's presses, so they end within an interval of the release. Presses made by hand
/// are told apart from a held button by their timing: only the remote hits its interval to within
/// milliseconds twice in a row, so the extra presses start with a held button's third code.
class HoldRepeater final {
public:
  /// @brief How far a held button's code may be from its interval.
  static constexpr std::chrono::milliseconds tolerance{ 20 };

  /// @brief Registers a code, whose own key press is the caller's.
  /// @param code The button.
  /// @param rule How it repeats.
  /// @param now When the code arrived.
  void onCode(const ButtonCode& code, const HoldRule& rule, Clock::time_point now) {
    const Clock::duration gap = now - lastCodeAt;
    const bool isSteady = (rule.presses > 0U) && (lastCode == code) &&
                          (gap >= (rule.interval - tolerance)) && (gap <= (rule.interval + tolerance));
    const bool isHeld = isSteady && wasSteady;
    wasSteady = isSteady;
    lastCode = code;
    lastCodeAt = now;
    pending = 0U;
    if(isHeld) {
      pending = static_cast<uint8_t>(rule.presses - 1U);
      spacing = Clock::duration(rule.interval) / rule.presses;
      nextAt = now + spacing;
    }
  }

  /// @brief Takes one press that has come due.
  /// @return `true` when the key is to be pressed now.
  [[nodiscard]] bool takeDue(Clock::time_point now) {
    if((pending == 0U) || (now < nextAt)) { return false; }
    --pending;
    nextAt += spacing;
    return true;
  }

  /// @brief When the next press comes due, if one is owed.
  [[nodiscard]] std::optional<Clock::time_point> getNextDue() const {
    if(pending == 0U) { return std::nullopt; }
    return nextAt;
  }

private:
  std::optional<ButtonCode> lastCode;
  Clock::time_point lastCodeAt;
  bool wasSteady = false; // The last code came one interval after the same one.
  uint8_t pending = 0U; // Presses still owed for the last code.
  Clock::duration spacing{ 0 };
  Clock::time_point nextAt;
};
