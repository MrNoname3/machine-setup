// Tests of ir-remote: the parts on their own, then the whole daemon on a pseudo-terminal in place
// of the receiver. Run with the directory of the maps the role ships, which have to be valid.
#include <fcntl.h>
#include <linux/input-event-codes.h>
#include <unistd.h>

#include <chrono>
#include <condition_variable>
#include <csignal>
#include <cstdint>
#include <cstdlib>
#include <expected>
#include <filesystem>
#include <format>
#include <fstream>
#include <iostream>
#include <mutex>
#include <source_location>
#include <span>
#include <sstream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#include "buttonCode.hpp"
#include "daemon.hpp"
#include "doublePress.hpp"
#include "holdRepeater.hpp"
#include "keyNames.hpp"
#include "mapStore.hpp"
#include "remoteMap.hpp"

namespace {
  using std::chrono::milliseconds;
  using Keys = std::vector<uint16_t>;

  constexpr ButtonCode volumeUp{ .address = 0x80d8U, .command = 0x10U };
  constexpr ButtonCode playPause{ .address = 0x80d8U, .command = 0x70U };

  void expect(bool condition, std::string_view what, std::source_location where = std::source_location::current()) {
    if(!condition) { throw std::runtime_error(std::format("line {}: {}", where.line(), what)); }
  }

  std::expected<RemoteMap, std::string> parseText(const std::string& text) {
    std::istringstream input(text);
    return RemoteMaps::parse(input);
  }

  /// @brief A directory of its own, removed at the end.
  class TemporaryDirectory final {
  public:
    TemporaryDirectory() {
      std::string name = (std::filesystem::temp_directory_path() / "ir-remote-XXXXXX").string();
      expect(::mkdtemp(name.data()) != nullptr, "mkdtemp");
      path = name;
    }
    ~TemporaryDirectory() {
      std::error_code ignored;
      std::filesystem::remove_all(path, ignored);
    }
    TemporaryDirectory(const TemporaryDirectory&) = delete;
    TemporaryDirectory& operator=(const TemporaryDirectory&) = delete;
    TemporaryDirectory(TemporaryDirectory&&) = delete;
    TemporaryDirectory& operator=(TemporaryDirectory&&) = delete;

    [[nodiscard]] const std::filesystem::path& getPath() const { return path; }

    /// @brief Replaces a file as editors do: a new one is renamed over it.
    void write(const std::string& name, const std::string& text) const {
      const std::filesystem::path draft = path / (name + ".new");
      std::ofstream(draft) << text;
      std::filesystem::rename(draft, path / name);
    }

  private:
    std::filesystem::path path;
  };

  /// @brief Keeps the keys pressed, for a test on another thread to wait for.
  class RecordingSink final : public KeySink {
  public:
    void press(std::span<const uint16_t> keys) override {
      const std::scoped_lock lock(mutex);
      pressed.emplace_back(keys.begin(), keys.end());
      changed.notify_all();
    }

    /// @brief Waits for the next press, up to two seconds.
    [[nodiscard]] Keys take() {
      std::unique_lock lock(mutex);
      expect(changed.wait_for(lock, std::chrono::seconds(2), [this] -> bool { return !pressed.empty(); }), "no key came");
      Keys keys = pressed.front();
      pressed.erase(pressed.begin());
      return keys;
    }

  private:
    std::mutex mutex;
    std::condition_variable changed;
    std::vector<Keys> pressed;
  };

  void testReaderJoinsThreeBytes() {
    ButtonCodeReader reader;
    const Clock::time_point start = Clock::now();
    expect(!reader.onByte(0x80U, start), "one byte is no code");
    expect(!reader.onByte(0xd8U, start), "two bytes are no code");
    expect(reader.onByte(0x10U, start) == volumeUp, "three bytes are a code");
    expect(!reader.onByte(0x80U, start), "the next code starts over");
  }

  void testReaderDropsACutOffCode() {
    ButtonCodeReader reader;
    const Clock::time_point start = Clock::now();
    expect(!reader.onByte(0xffU, start), "the rest of a cut-off code");
    const Clock::time_point later = start + milliseconds(500);
    expect(!reader.onByte(0x80U, later) && !reader.onByte(0xd8U, later), "a pause starts a new code");
    expect(reader.onByte(0x10U, later) == volumeUp, "the code after the pause is whole");
  }

  void testHeldButtonRepeatsEvenly() {
    HoldRepeater repeater;
    const HoldRule rule{ .interval = milliseconds(500), .presses = 4U };
    const Clock::time_point start = Clock::now();
    repeater.onCode(volumeUp, rule, start);
    expect(!repeater.getNextDue(), "a single press does not repeat");

    repeater.onCode(volumeUp, rule, start + milliseconds(505));
    expect(!repeater.getNextDue(), "two presses an interval apart may be by hand");
    const Clock::time_point third = start + milliseconds(1008);
    repeater.onCode(volumeUp, rule, third);
    expect(repeater.getNextDue() == third + milliseconds(125), "the presses are spread over the interval");
    expect(!repeater.takeDue(third + milliseconds(124)), "not due yet");
    uint32_t presses = 0U;
    for(uint32_t i = 0U; i < 2000U; i++) { presses += repeater.takeDue(third + milliseconds(i)) ? 1U : 0U; }
    expect(presses == 3U, "with the code's own press an interval has four");
  }

  void testPressesByHandDoNotRepeat() {
    HoldRepeater repeater;
    const HoldRule rule{ .interval = milliseconds(500), .presses = 4U };
    const Clock::time_point start = Clock::now();
    repeater.onCode(volumeUp, rule, start);
    repeater.onCode(volumeUp, rule, start + milliseconds(300));
    expect(!repeater.getNextDue(), "a quick second press is no held button");
    repeater.onCode(volumeUp, rule, start + milliseconds(800));
    repeater.onCode(volumeUp, rule, start + milliseconds(1240));
    expect(!repeater.getNextDue(), "nor are presses that miss the interval once");
    repeater.onCode(volumeUp, rule, start + milliseconds(1740));
    repeater.onCode(playPause, rule, start + milliseconds(2240));
    expect(!repeater.getNextDue(), "nor is another button");
    repeater.onCode(playPause, {}, start + milliseconds(2740));
    repeater.onCode(playPause, {}, start + milliseconds(3240));
    expect(!repeater.getNextDue(), "nor one without a rule");
  }

  void testDoublePress() {
    DoublePress doublePress;
    const DoubleRule rule{ .interval = milliseconds(700), .keys = { KEY_POWER } };
    const Clock::time_point start = Clock::now();
    expect(!doublePress.onCode(playPause, rule, start), "one press");
    expect(doublePress.onCode(playPause, rule, start + milliseconds(700)), "a quick second one");
    expect(!doublePress.onCode(playPause, rule, start + milliseconds(900)), "a third starts over");
    expect(!doublePress.onCode(playPause, rule, start + milliseconds(1601)), "a slow press is a first one");
    expect(!doublePress.onCode(volumeUp, rule, start + milliseconds(1700)), "another button is no second press");
    expect(!doublePress.onCode(playPause, rule, start + milliseconds(1800)), "nor is one after another button");
    expect(!doublePress.onCode(playPause, {}, start + milliseconds(1900)), "nor one without a rule");
  }

  void testKeyNames() {
    expect(KeyNames::find("KEY_ESC") == KEY_ESC, "KEY_ESC");
    expect(KeyNames::find("KEY_PLAYPAUSE") == KEY_PLAYPAUSE, "KEY_PLAYPAUSE");
    expect(!KeyNames::find("KEY_ES") && !KeyNames::find("KEY_MAX") && !KeyNames::find(""), "names that are no key");
  }

  void testMapIsRead() {
    const std::expected<RemoteMap, std::string> map = parseText(
        "# a comment\naddress 0x80d8\nhold-interval 505\ndouble-interval 700\n\n0x10 KEY_VOLUMEUP hold=4 # louder\n112 KEY_LEFTALT+KEY_F4 double=KEY_LEFTCTRL+KEY_Q\n");
    expect(map.has_value() && (map->size() == 2U), "two buttons");
    const KeyAction& louder = map->at(volumeUp);
    expect((louder.keys == Keys{ KEY_VOLUMEUP }) && (louder.hold.presses == 4U) && (louder.hold.interval == milliseconds(505)), "the held button");
    expect(map->at(playPause).keys == Keys{ KEY_LEFTALT, KEY_F4 }, "the key combination");
    const DoubleRule& twice = map->at(playPause).doublePress;
    expect((twice.keys == Keys{ KEY_LEFTCTRL, KEY_Q }) && (twice.interval == milliseconds(700)), "the double press");
  }

  void testMapErrorsAreFound() {
    const std::string address = "address 0x80d8\n";
    const std::vector<std::string> broken{
      "0x10 KEY_UP",
      "address",
      "address 0x10000",
      "address 0x80d8 0x80d9",
      address + "0x100 KEY_UP",
      address + "-1 KEY_UP",
      address + "0x KEY_UP",
      address + "0x1g KEY_UP",
      address + "0x10",
      address + "0x10 KEY_NOPE",
      address + "0x10 KEY_UP+",
      address + "0x10 KEY_UP hold=2",
      address + "0x10 KEY_UP KEY_DOWN",
      address + "0x10 KEY_UP double=KEY_DOWN",
      address + "double-interval 700\n0x10 KEY_UP double=",
      address + "double-interval 700\n0x10 KEY_UP double=KEY_NOPE",
      address + "0x10 KEY_UP\n0x10 KEY_DOWN",
      address + "hold-interval 505\n0x10 KEY_UP hold=21",
      address + "hold-interval 505\n0x10 KEY_UP hold=2 hold=3",
    };
    for(const std::string& text : broken) { expect(!parseText(text), "accepted: " + text); }
    expect(parseText(address + "\n0x10 KEY_NOPE").error().starts_with("line 3:"), "the error names its line");
  }

  void testBrokenFileKeepsItsButtons() {
    const TemporaryDirectory directory;
    MapStore maps(directory.getPath());
    directory.write("a.map", "address 0x80d8\n0x10 KEY_VOLUMEUP\n");
    directory.write("b.map", "address 0x80d8\n0x10 KEY_UP\n0x70 KEY_PLAYPAUSE\n");
    maps.reload();
    expect((maps.find(volumeUp) != nullptr) && (maps.find(volumeUp)->keys == Keys{ KEY_VOLUMEUP }), "the first map wins");
    directory.write("b.map", "nonsense\n");
    maps.reload();
    expect(maps.find(playPause) != nullptr, "a broken file keeps its buttons");
    std::filesystem::remove(directory.getPath() / "b.map");
    maps.reload();
    expect(maps.find(playPause) == nullptr, "a removed one does not");
  }

  void testDaemon() {
    const TemporaryDirectory directory;
    directory.write("test.map", "address 0x80d8\nhold-interval 100\ndouble-interval 700\n0x10 KEY_VOLUMEUP hold=3\n0x70 KEY_PLAYPAUSE double=KEY_POWER\n");
    const UniqueFd receiver(::posix_openpt(O_RDWR | O_NOCTTY), "posix_openpt");
    expect((::grantpt(receiver.get()) == 0) && (::unlockpt(receiver.get()) == 0), "pseudo-terminal");
    const std::string port = ::ptsname(receiver.get()); // NOLINT(concurrency-mt-unsafe): no other thread yet
    const auto send = [&receiver](const std::vector<uint8_t>& bytes) -> void {
      expect(::write(receiver.get(), bytes.data(), bytes.size()) == static_cast<ssize_t>(bytes.size()), "write");
    };

    RecordingSink sink;
    Daemon daemon(port, directory.getPath(), sink);
    std::jthread thread([&daemon] -> void { daemon.run(); });
    try {
      send({ 0x80U, 0xd8U, 0x70U });
      expect(sink.take() == Keys{ KEY_PLAYPAUSE }, "a button presses its key");
      send({ 0x80U, 0xd8U, 0x70U });
      expect(sink.take() == Keys{ KEY_PLAYPAUSE }, "the second press has the button's key first");
      expect(sink.take() == Keys{ KEY_POWER }, "then the double press's");

      send({ 0x80U, 0xd8U, 0x10U });
      for(uint32_t i = 0U; i < 2U; i++) {
        std::this_thread::sleep_for(milliseconds(100));
        send({ 0x80U, 0xd8U, 0x10U });
      }
      for(uint32_t i = 0U; i < 5U; i++) { expect(sink.take() == Keys{ KEY_VOLUMEUP }, "a held button repeats"); }

      // A button pressed after a change always gets the new key, however the change falls.
      for(uint32_t i = 0U; i < 300U; i++) {
        const bool isStop = (i % 2U) == 0U;
        directory.write("test.map", std::format("address 0x80d8\n0x70 {}\n", isStop ? "KEY_STOPCD" : "KEY_PLAYPAUSE"));
        send({ 0x80U, 0xd8U, 0x70U });
        expect(sink.take() == Keys{ isStop ? uint16_t{ KEY_STOPCD } : uint16_t{ KEY_PLAYPAUSE } }, "a changed map is read without a restart");
      }
    } catch(...) {
      ::kill(::getpid(), SIGTERM);
      throw;
    }
    ::kill(::getpid(), SIGTERM);
  }

  void testShippedMaps(const std::filesystem::path& directory) {
    uint32_t count = 0U;
    for(const std::filesystem::directory_entry& entry : std::filesystem::directory_iterator(directory)) {
      const std::expected<RemoteMap, std::string> map = RemoteMaps::load(entry.path());
      expect(map.has_value(), map ? "" : map.error());
      // XKB, and with it every desktop, knows only the key codes up to 247.
      for(const auto& [code, action] : *map) {
        for(const uint16_t key : action.keys) { expect(key <= 247U, code.toString() + " has a key the desktop cannot see"); }
      }
      ++count;
    }
    expect(count > 0U, "no maps found");
  }
} // namespace

int main(int argc, char** argv) {
  try {
    expect(argc == 2, "usage: ir-remote-test MAPDIR");
    testReaderJoinsThreeBytes();
    testReaderDropsACutOffCode();
    testHeldButtonRepeatsEvenly();
    testPressesByHandDoNotRepeat();
    testDoublePress();
    testKeyNames();
    testMapIsRead();
    testMapErrorsAreFound();
    testBrokenFileKeepsItsButtons();
    testDaemon();
    testShippedMaps(argv[1]);
    std::cout << "all passed\n";
    return EXIT_SUCCESS;
  } catch(const std::exception& error) {
    std::cerr << "FAILED " << error.what() << '\n';
    return EXIT_FAILURE;
  }
}
