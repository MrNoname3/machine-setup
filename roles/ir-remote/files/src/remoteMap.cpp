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
  constexpr uint32_t maxIntervalMs = 5000U;
  constexpr uint32_t maxHoldPresses = 20U;
  constexpr std::string_view holdOption = "hold=";
  constexpr std::string_view doubleOption = "double=";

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

  /// @brief Reads key names joined by +.
  std::expected<std::vector<uint16_t>, std::string> parseKeys(std::string_view text) {
    if(text.empty()) { return std::unexpected("a key is missing"); }
    std::vector<uint16_t> keys;
    for(const auto part : std::views::split(text, '+')) {
      const std::string_view name(part.begin(), part.end());
      const std::optional<uint16_t> key = KeyNames::find(name);
      if(!key) { return std::unexpected(std::format("there is no key \"{}\"", name)); }
      keys.push_back(*key);
    }
    return keys;
  }

  /// @brief Reads a map line by line, keeping what the header lines set for the ones below them.
  class Parser final {
  public:
    [[nodiscard]] Status onLine(const Words& words) {
      if(words.empty()) { return {}; }
      if(words.front() == "address") { return onAddress(words); }
      if(words.front() == "hold-interval") { return onInterval(words, holdInterval); }
      if(words.front() == "double-interval") { return onInterval(words, doubleInterval); }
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

    [[nodiscard]] static Status onInterval(const Words& words, std::chrono::milliseconds& interval) {
      if(words.size() != 2U) { return std::unexpected(words[0] + " takes one number"); }
      return parseNumber(words[1], maxIntervalMs).transform([&interval](uint32_t value) -> void {
        interval = std::chrono::milliseconds(value);
      });
    }

    [[nodiscard]] Status onButton(const Words& words) {
      const std::expected<uint32_t, std::string> command = parseNumber(words[0], std::numeric_limits<uint8_t>::max());
      if(!command) { return std::unexpected(command.error()); }
      if(!address) { return std::unexpected("a button needs an address line above it"); }
      if((words.size() < 2U) || (words.size() > 3U)) { return std::unexpected("a button takes a key and at most one option"); }

      const std::expected<std::vector<uint16_t>, std::string> keys = parseKeys(words[1]);
      if(!keys) { return std::unexpected(keys.error()); }
      KeyAction action{ .keys = *keys, .hold = {}, .doublePress = {} };
      if(words.size() == 3U) {
        const Status option = parseOption(words[2], action);
        if(!option) { return std::unexpected(option.error()); }
      }

      const ButtonCode code{ .address = *address, .command = static_cast<uint8_t>(*command) };
      if(!buttons.emplace(code, std::move(action)).second) { return std::unexpected(code.toString() + " is listed twice"); }
      return {};
    }

    [[nodiscard]] Status parseOption(std::string_view option, KeyAction& action) const {
      if(option.starts_with(doubleOption)) {
        if(doubleInterval.count() == 0) { return std::unexpected("double= needs a double-interval line above it"); }
        return parseKeys(option.substr(doubleOption.size())).transform([this, &action](const std::vector<uint16_t>& keys) -> void {
          action.doublePress = { .interval = doubleInterval, .keys = keys };
        });
      }
      if(!option.starts_with(holdOption)) { return std::unexpected(std::format("there is no option \"{}\"", option)); }
      if(holdInterval.count() == 0) { return std::unexpected("hold= needs a hold-interval line above it"); }
      return parseNumber(option.substr(holdOption.size()), maxHoldPresses).transform([this, &action](uint32_t presses) -> void {
        action.hold = { .interval = holdInterval, .presses = static_cast<uint8_t>(presses) };
      });
    }

    std::optional<uint16_t> address;
    std::chrono::milliseconds holdInterval{ 0 };
    std::chrono::milliseconds doubleInterval{ 0 };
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
