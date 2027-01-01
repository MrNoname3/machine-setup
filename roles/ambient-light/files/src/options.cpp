#include "options.hpp"

#include <array>
#include <charconv>
#include <cstddef>
#include <cstdint>
#include <format>
#include <optional>
#include <ranges>
#include <system_error>

#include "ledProtocol.hpp"

namespace {
  std::optional<uint32_t> parseNumber(std::string_view text, uint32_t limit) {
    uint32_t number = 0U;
    const std::from_chars_result result = std::from_chars(text.begin(), text.end(), number);
    if((result.ec != std::errc{}) || (result.ptr != text.end()) || (number > limit)) { return std::nullopt; }
    return number;
  }

  bool setNumber(uint32_t& target, std::string_view text, uint32_t limit) {
    const std::optional<uint32_t> number = parseNumber(text, limit);
    target = number.value_or(target);
    return number.has_value();
  }

  bool setShare(double& target, std::string_view text) {
    const std::optional<uint32_t> percent = parseNumber(text, 100U);
    if(percent) { target = *percent / 100.0; }
    return percent.has_value();
  }

  bool setWhite(std::array<double, 3U>& white, std::string_view text) {
    size_t count = 0U;
    for(const auto part : std::views::split(text, ',')) {
      if((count == white.size()) || !setShare(white.at(count), std::string_view(part))) { return false; }
      ++count;
    }
    return count == white.size();
  }

  bool setSmoothing(std::chrono::milliseconds& target, std::string_view text) {
    const std::optional<uint32_t> number = parseNumber(text, 10000U);
    if(number) { target = std::chrono::milliseconds(*number); }
    return number.has_value();
  }

  bool setStart(bool& startsRight, std::string_view text) {
    startsRight = text == "right";
    return startsRight || (text == "left");
  }

  bool setOption(Options& options, std::string_view name, std::string_view value) {
    constexpr uint32_t maxLeds = LedProtocol::maxLeds;
    if(name == "--left") { return setNumber(options.layout.left, value, maxLeds); }
    if(name == "--top") { return setNumber(options.layout.top, value, maxLeds); }
    if(name == "--right") { return setNumber(options.layout.right, value, maxLeds); }
    if(name == "--start") { return setStart(options.layout.startsRight, value); }
    if(name == "--brightness") { return setShare(options.light.brightness, value); }
    if(name == "--white") { return setWhite(options.light.white, value); }
    if(name == "--max-current") { return setNumber(options.light.maxCurrent, value, 100000U); }
    if(name == "--smoothing") { return setSmoothing(options.light.smoothing, value); }
    return false;
  }
} // namespace

std::expected<Options, std::string> Options::parse(std::span<char* const> arguments) {
  Options options;
  for(const std::string_view argument : arguments) {
    if(!argument.starts_with("--")) {
      if(!options.device.empty()) { return std::unexpected("more than one device"); }
      options.device = argument;
      continue;
    }
    const size_t equals = argument.find('=');
    if((equals == std::string_view::npos) || !setOption(options, argument.substr(0U, equals), argument.substr(equals + 1U))) {
      return std::unexpected(std::format("not understood: {}", argument));
    }
  }
  if(options.device.empty()) { return std::unexpected("no device"); }
  const uint32_t count = options.layout.getCount();
  if((count == 0U) || (count > LedProtocol::maxLeds)) { return std::unexpected(std::format("{} LEDs; 1 to {} are possible", count, LedProtocol::maxLeds)); }
  return options;
}
