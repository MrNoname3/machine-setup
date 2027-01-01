#include "ledProtocol.hpp"

#include <stdexcept>

namespace {
  constexpr std::array<uint8_t, 2U> marker{ 0x41U, 0x4cU };
  constexpr uint8_t greetingByte = 0x52U;
  constexpr uint8_t shownByte = 0x06U;
  constexpr uint8_t refusedByte = 0x15U;

  uint16_t getCrc(std::span<const uint8_t> bytes) {
    constexpr uint32_t polynomial = 0x1021U;
    uint32_t crc = 0U;
    for(const uint8_t byte : bytes) {
      crc ^= static_cast<uint32_t>(byte) << 8U;
      for(uint32_t i = 0U; i < 8U; i++) { crc = (crc << 1U) ^ (((crc & 0x8000U) != 0U) ? polynomial : 0U); }
    }
    return static_cast<uint16_t>(crc);
  }
} // namespace

std::vector<uint8_t> LedProtocol::encode(std::span<const Rgb> colors) {
  if(colors.empty() || (colors.size() > maxLeds)) { throw std::invalid_argument("a frame holds 1 to 255 LEDs"); }
  std::vector<uint8_t> frame(marker.begin(), marker.end());
  frame.reserve(marker.size() + 4U + (3U * colors.size()));
  frame.push_back(version);
  frame.push_back(static_cast<uint8_t>(colors.size()));
  for(const Rgb& color : colors) { frame.insert(frame.end(), { color.red, color.green, color.blue }); }
  const uint16_t crc = getCrc(std::span(frame).subspan(marker.size()));
  frame.push_back(static_cast<uint8_t>(crc & 0xffU));
  frame.push_back(static_cast<uint8_t>(crc >> 8U));
  return frame;
}

std::optional<LedReply> LedReplyReader::onByte(uint8_t byte) {
  if((received > 0U) || (byte == greetingByte)) {
    greeting.at(received) = byte;
    ++received;
    if(received < greeting.size()) { return std::nullopt; }
    received = 0U;
    return LedReply{ .kind = LedReply::Kind::ready, .version = greeting[1], .maxLeds = greeting[2] };
  }
  if(byte == shownByte) { return LedReply{ .kind = LedReply::Kind::shown }; }
  if(byte == refusedByte) { return LedReply{ .kind = LedReply::Kind::refused }; }
  return std::nullopt;
}
