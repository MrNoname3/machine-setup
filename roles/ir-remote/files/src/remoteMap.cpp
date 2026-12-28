#include "remoteMap.hpp"

#include <charconv>
#include <chrono>
#include <format>
#include <fstream>
#include <limits>
#include <optional>
#include <ranges>
#include <sstream>
#include <string_view>
#include <system_error>

#include "keyNames.hpp"

namespace {
  constexpr uint32_t maxHoldIntervalMs = 5000U;
  constexpr uint32_t maxHoldPresses = 20U;
  constexpr std::string_view holdOption = "hold=";

  using Words = std::vector<std::string>;
  using Status = std::expected<void, std::string>;

  /// @brief Reads a decimal number, or a hexadecimal one after 0x.
  std::expected<uint32_t, std::string> parseNumber(std::string_view text, uint32_t max) {
    const bool isHex = text.starts_with("0x");
    const std::string_view digits = isHex ? text.substr(2U) : text;
    uint32_t value = 0U;
    const std::from_chars_result result = std::from_chars(digits.data(), digits.data() + digits.size(), value, isHex ? 16 : 10);
    if((result.ec != std::errc{}) || (result.ptr != (digits.data() + digits.size()))) {
      return std::unexpected(std::format("\"{}\" is not a number", text));
    }
    if(value > max) { return std::unexpected(std::format("{} is over the limit of {}", text, max)); }
    return value;
  }

  Words splitWords(const std::string& line) {
    std::istringstream input(line.substr(0U, line.find('#')));
    Words words;
    for(std::string word; input >> word;) { words.push_back(word); }
    return words;
  }

  /// @brief Reads a map line by line, keeping what the header lines set for the ones below them.
  class Parser final {
  public:
    [[nodiscard]] Status onLine(const Words& words) {
      if(words.empty()) { return {}; }
      if(words.front() == "address") { return onAddress(words); }
      if(words.front() == "hold-interval") { return onHoldInterval(words); }
      return onButton(words);
    }

    [[nodiscard]] RemoteMap takeButtons() { return std::move(buttons); }

  private:
    [[nodiscard]] Status onAddress(const Words& words) {
      if(words.size() != 2U) { return std::unexpected("address takes one number"); }
      return parseNumber(words[1], std::numeric_limits<uint16_t>::max()).transform([this](uint32_t value) -> void {
        address = static_cast<uint16_t>(value);
      });
    }

    [[nodiscard]] Status onHoldInterval(const Words& words) {
      if(words.size() != 2U) { return std::unexpected("hold-interval takes one number"); }
      return parseNumber(words[1], maxHoldIntervalMs).transform([this](uint32_t value) -> void {
        holdInterval = std::chrono::milliseconds(value);
      });
    }

    [[nodiscard]] Status onButton(const Words& words) {
      const std::expected<uint32_t, std::string> command = parseNumber(words[0], std::numeric_limits<uint8_t>::max());
      if(!command) { return std::unexpected(command.error()); }
      if(!address) { return std::unexpected("a button needs an address line above it"); }
      if((words.size() < 2U) || (words.size() > 3U)) { return std::unexpected("a button takes a key and at most one option"); }

      KeyAction action;
      for(const auto part : std::views::split(words[1], '+')) {
        const std::string_view name(part.begin(), part.end());
        const std::optional<uint16_t> key = KeyNames::find(name);
        if(!key) { return std::unexpected(std::format("there is no key \"{}\"", name)); }
        action.keys.push_back(*key);
      }
      if(words.size() == 3U) {
        const std::expected<HoldRule, std::string> hold = parseHold(words[2]);
        if(!hold) { return std::unexpected(hold.error()); }
        action.hold = *hold;
      }

      const ButtonCode code{ .address = *address, .command = static_cast<uint8_t>(*command) };
      if(!buttons.emplace(code, std::move(action)).second) { return std::unexpected(code.toString() + " is listed twice"); }
      return {};
    }

    [[nodiscard]] std::expected<HoldRule, std::string> parseHold(std::string_view option) const {
      if(!option.starts_with(holdOption)) { return std::unexpected(std::format("there is no option \"{}\"", option)); }
      if(holdInterval.count() == 0) { return std::unexpected("hold= needs a hold-interval line above it"); }
      return parseNumber(option.substr(holdOption.size()), maxHoldPresses).transform([this](uint32_t presses) -> HoldRule {
        return { .interval = holdInterval, .presses = static_cast<uint8_t>(presses) };
      });
    }

    std::optional<uint16_t> address;
    std::chrono::milliseconds holdInterval{ 0 };
    RemoteMap buttons;
  };
} // namespace

std::expected<RemoteMap, std::string> RemoteMaps::parse(std::istream& input) {
  Parser parser;
  uint32_t lineNumber = 0U;
  for(std::string line; std::getline(input, line);) {
    ++lineNumber;
    const Status status = parser.onLine(splitWords(line));
    if(!status) { return std::unexpected(std::format("line {}: {}", lineNumber, status.error())); }
  }
  if(input.bad()) { return std::unexpected("read error"); }
  return parser.takeButtons();
}

std::expected<RemoteMap, std::string> RemoteMaps::load(const std::filesystem::path& path) {
  std::ifstream input(path);
  if(!input) { return std::unexpected(path.string() + ": cannot be opened"); }
  return parse(input).transform_error([&path](const std::string& error) -> std::string {
    return std::format("{}: {}", path.string(), error);
  });
}
