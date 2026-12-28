#pragma once
#include <array>
#include <chrono>
#include <compare>
#include <cstddef>
#include <cstdint>
#include <format>
#include <optional>
#include <string>

using Clock = std::chrono::steady_clock;

/// @brief One button of one remote, as its NEC code names it.
struct ButtonCode {
  uint16_t address = 0U; // The remote.
  uint8_t command = 0U;  // The button.

  auto operator<=>(const ButtonCode&) const = default;

  [[nodiscard]] std::string toString() const {
    return std::format("button 0x{:02x} of remote 0x{:04x}", command, address);
  }
};

/// @brief Puts the receiver's bytes together into button codes.
/// @details The YS-IRTM sends three bytes per code: the address, high byte first, and the
/// command. Nothing marks where a code starts, so a pause between bytes does.
class ButtonCodeReader final {
public:
  /// @brief Longest pause inside a code; its three bytes take about 3 ms at 9600 baud.
  static constexpr std::chrono::milliseconds maxByteGap{ 50 };

  /// @brief Takes the next byte.
  /// @param byte The byte received.
  /// @param now When it arrived.
  /// @return The code this byte completes, if it does.
  [[nodiscard]] std::optional<ButtonCode> onByte(uint8_t byte, Clock::time_point now) {
    if((now - lastByteAt) > maxByteGap) { received = 0U; }
    lastByteAt = now;
    bytes.at(received) = byte;
    ++received;
    if(received < bytes.size()) { return std::nullopt; }
    received = 0U;
    const uint32_t address = (static_cast<uint32_t>(bytes[0]) << 8U) | bytes[1];
    return ButtonCode{ .address = static_cast<uint16_t>(address), .command = bytes[2] };
  }

private:
  std::array<uint8_t, 3U> bytes{};
  size_t received = 0U;
  Clock::time_point lastByteAt;
};
