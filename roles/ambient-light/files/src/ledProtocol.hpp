#pragma once
#include <array>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <span>
#include <vector>

#include "picture.hpp"

/// @brief What goes to the LED board: one frame of colours.
/// @details "AL", the protocol version, the number of LEDs, red, green and blue of each, then the
/// CRC16 (polynomial 0x1021, initial value 0) of everything after "AL", low byte first.
namespace LedProtocol {
  constexpr uint8_t version = 1U;
  constexpr size_t maxLeds = 255U;

  /// @brief Packs the colours of the whole strip.
  /// @param colors One for each LED, from the strip's start; 1 to `maxLeds` of them.
  [[nodiscard]] std::vector<uint8_t> encode(std::span<const Rgb> colors);
} // namespace LedProtocol

/// @brief What the board answers.
struct LedReply {
  enum class Kind : uint8_t {
    ready,   // It has started and takes frames.
    shown,   // The last frame is on the strip.
    refused, // The last frame was damaged or does not suit the board.
  };
  Kind kind = Kind::shown;
  uint8_t version = 0U; // Of `ready` alone.
  uint8_t maxLeds = 0U; // Of `ready` alone.

  bool operator==(const LedReply&) const = default;
};

/// @brief Puts the board's bytes together into answers.
class LedReplyReader final {
public:
  /// @brief Takes the next byte.
  /// @return The answer this byte completes, if it does.
  [[nodiscard]] std::optional<LedReply> onByte(uint8_t byte);

private:
  std::array<uint8_t, 3U> greeting{};
  size_t received = 0U; // Bytes of the greeting so far.
};
