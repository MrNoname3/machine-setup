// Tests of ambient-light: the parts on their own, then the whole daemon on a pseudo-terminal, with
// a board and a screen played by the test. Reading the real screen (drmScreen) is not covered.
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <csignal>
#include <cstdint>
#include <cstdlib>
#include <expected>
#include <format>
#include <exception>
#include <functional>
#include <iostream>
#include <mutex>
#include <optional>
#include <source_location>
#include <span>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#include "blackBars.hpp"
#include "daemon.hpp"
#include "ledLayout.hpp"
#include "ledProtocol.hpp"
#include "lightMixer.hpp"
#include "options.hpp"
#include "picture.hpp"
#include "pictureSource.hpp"
#include "uniqueFd.hpp"

namespace {
  using std::chrono::milliseconds;
  using Bytes = std::vector<uint8_t>;

  constexpr Rgb black{};
  constexpr Rgb white{ .red = 255U, .green = 255U, .blue = 255U };
  constexpr Rgb red{ .red = 255U };
  constexpr Rgb green{ .green = 255U };
  constexpr Rgb blue{ .blue = 255U };
  constexpr Bytes::value_type shownByte = 0x06U;
  constexpr Bytes::value_type refusedByte = 0x15U;

  void expect(bool condition, std::string_view what, std::source_location where = std::source_location::current()) {
    if(!condition) { throw std::runtime_error(std::format("line {}: {}", where.line(), what)); }
  }

  void expectThrow(const std::function<void()>& action, std::string_view message, std::source_location where = std::source_location::current()) {
    std::string caught = "nothing";
    try {
      action();
    } catch(const std::runtime_error& error) { caught = error.what(); }
    expect(caught.contains(message), std::format("expected '{}', got '{}'", message, caught), where);
  }

  void fill(Picture& picture, const Zone& zone, const Rgb& color) {
    for(uint32_t row = zone.firstRow; row < zone.endRow; row++) {
      for(uint32_t column = zone.firstColumn; column < zone.endColumn; column++) { picture.at(column, row) = color; }
    }
  }

  // A film of one colour, with black bars of the given size around it.
  Picture makeFilm(const Rgb& color, const Bars& bars = {}) {
    Picture picture;
    fill(picture, { .firstColumn = bars.columns, .endColumn = Picture::width - bars.columns, .firstRow = bars.rows, .endRow = Picture::height - bars.rows }, color);
    return picture;
  }

  constexpr LightSettings atOnce{ .smoothing = milliseconds(0) };

  void testFrameIsPacked() {
    const std::array<Rgb, 3U> colors{ red, Rgb{ .red = 0U, .green = 128U, .blue = 255U }, Rgb{ .red = 1U, .green = 2U, .blue = 3U } };
    const Bytes expected{ 0x41U, 0x4cU, 0x01U, 0x03U, 0xffU, 0x00U, 0x00U, 0x00U, 0x80U, 0xffU, 0x01U, 0x02U, 0x03U, 0xf9U, 0xedU };
    expect(LedProtocol::encode(colors) == expected, "the protocol's test vector");
  }

  void testRepliesAreRead() {
    LedReplyReader reader;
    expect(!reader.onByte(0x00U), "noise is no answer");
    constexpr LedReply shown{ .kind = LedReply::Kind::shown };
    expect(reader.onByte(shownByte) == shown, "shown");
    expect(reader.onByte(refusedByte) == LedReply{ .kind = LedReply::Kind::refused }, "refused");
    expect(!reader.onByte(0x52U) && !reader.onByte(0x06U), "a greeting takes three bytes, whatever they hold");
    expect(reader.onByte(0x15U) == LedReply{ .kind = LedReply::Kind::ready, .version = 0x06U, .maxLeds = 0x15U }, "the greeting's contents");
    expect(reader.onByte(shownByte) == shown, "an answer after the greeting");
  }

  void testZonesFollowTheStrip() {
    const LedLayout layout{ .left = 2U, .top = 4U, .right = 2U };
    std::vector<Zone> zones = layout.getZones({});
    expect(zones.size() == 8U, "a zone for each LED");
    expect(zones[0] == Zone{ .firstColumn = 0U, .endColumn = 8U, .firstRow = 18U, .endRow = 36U }, "the strip starts at the bottom left");
    expect(zones[2] == Zone{ .firstColumn = 0U, .endColumn = 16U, .firstRow = 0U, .endRow = 6U }, "the top goes left to right");
    expect(zones[7] == Zone{ .firstColumn = 56U, .endColumn = 64U, .firstRow = 18U, .endRow = 36U }, "the strip ends at the bottom right");

    const LedLayout mirrored{ .left = 2U, .top = 4U, .right = 2U, .startsRight = true };
    std::ranges::reverse(zones);
    expect(mirrored.getZones({}) == zones, "a strip from the other corner runs backwards");

    expect(layout.getZones({ .rows = 4U })[2].firstRow == 5U, "the top lies below the bar and its blended line");
    expect(layout.getZones({ .columns = 8U })[0].firstColumn == 9U, "the sides lie inside the bars");
  }

  void testEveryZoneIsInside() {
    for(uint32_t count = 1U; count <= LedProtocol::maxLeds; count++) {
      const LedLayout layout{ .left = count, .top = count, .right = count };
      for(const Zone& zone : layout.getZones({ .rows = Picture::height / 6U, .columns = Picture::width / 6U })) {
        expect((zone.firstColumn < zone.endColumn) && (zone.endColumn <= Picture::width), "columns of a zone");
        expect((zone.firstRow < zone.endRow) && (zone.endRow <= Picture::height), "rows of a zone");
      }
    }
  }

  void testBarsAreFound() {
    constexpr Bars cinema{ .rows = 4U };
    BlackBars bars;
    const Clock::time_point start = Clock::now();
    expect(bars.onPicture(makeFilm(white, cinema), start) == Bars{}, "bars do not count at once");
    expect(bars.onPicture(makeFilm(white, cinema), start + BlackBars::settling) == cinema, "bars that stay do");

    Picture subtitled = makeFilm(white, cinema);
    subtitled.at(30U, 34U) = white;
    expect(bars.onPicture(subtitled, start + milliseconds(1000)) == cinema, "a subtitle in one bar");
    expect(bars.onPicture(subtitled, start + milliseconds(2000)) == cinema, "a subtitle that stays");
    expect(bars.onPicture(Picture(), start + milliseconds(3000)) == cinema, "a black picture");
    expect(bars.onPicture(Picture(), start + milliseconds(4000)) == cinema, "a black picture that stays");

    expect(bars.onPicture(makeFilm(white), start + milliseconds(5000)) == cinema, "a full picture does not count at once");
    expect(bars.onPicture(makeFilm(white), start + milliseconds(5000) + BlackBars::settling) == Bars{}, "a full picture that stays does");
  }

  void testBarsNeedBothEdges() {
    BlackBars bars;
    Picture sky = makeFilm(white);
    fill(sky, { .firstColumn = 0U, .endColumn = Picture::width, .firstRow = 0U, .endRow = 5U }, black);
    const Clock::time_point start = Clock::now();
    static_cast<void>(bars.onPicture(sky, start));
    expect(bars.onPicture(sky, start + milliseconds(1000)) == Bars{}, "a dark sky is no bar");
  }

  void testLightFollowsTheEdges() {
    Picture picture;
    fill(picture, { .firstColumn = 0U, .endColumn = 8U, .firstRow = 6U, .endRow = 36U }, red);
    fill(picture, { .firstColumn = 8U, .endColumn = 56U, .firstRow = 0U, .endRow = 6U }, green);
    fill(picture, { .firstColumn = 56U, .endColumn = 64U, .firstRow = 6U, .endRow = 36U }, blue);
    LightMixer mixer({ .left = 6U, .top = 8U, .right = 6U }, atOnce);
    const std::vector<Rgb> colors = mixer.mix(picture, Clock::now());
    expect((colors[0] == red) && (colors[4] == red), "the left edge");
    expect((colors[7] == green) && (colors[12] == green), "the top edge");
    expect((colors[15] == blue) && (colors[19] == blue), "the right edge");
  }

  void testLightIsLinear() {
    LightMixer mixer({ .top = 1U }, atOnce);
    constexpr Rgb grey{ .red = 128U, .green = 128U, .blue = 128U };
    expect(mixer.mix(makeFilm(grey), Clock::now())[0].red == 55U, "the screen's middle grey is a fifth of its light");
    Picture halves = makeFilm(white);
    fill(halves, { .firstColumn = 0U, .endColumn = Picture::width / 2U, .firstRow = 0U, .endRow = Picture::height }, black);
    expect(mixer.mix(halves, Clock::now())[0].red == 128U, "half white is half the light");
  }

  void testLightIsSmoothed() {
    LightMixer mixer({ .top = 1U }, { .smoothing = milliseconds(100) });
    const Clock::time_point start = Clock::now();
    expect(mixer.mix(makeFilm(black), start)[0] == black, "dark at first");
    expect(mixer.mix(makeFilm(white), start + milliseconds(100))[0].red == 161U, "63 % of the way after one time constant");
    expect(mixer.mix(makeFilm(white), start + milliseconds(1100))[0] == white, "there in the end");
    expect(mixer.mix(std::nullopt, start + milliseconds(2100))[0] == black, "a screen that is off darkens the strip");
  }

  void testLightSettings() {
    LightMixer mixer({ .top = 1U }, { .brightness = 0.5, .white = { 1.0, 0.5, 0.0 }, .smoothing = milliseconds(0) });
    expect(mixer.mix(makeFilm(white), Clock::now())[0] == Rgb{ .red = 128U, .green = 64U, .blue = 0U }, "brightness and white");
  }

  void testCurrentIsLimited() {
    constexpr LedLayout layout{ .left = 24U, .top = 42U, .right = 24U };
    const auto getCurrent = [](const std::vector<Rgb>& colors) -> double {
      double current = static_cast<double>(colors.size());
      for(const Rgb& color : colors) { current += (static_cast<double>(color.red) + color.green + color.blue) * 20.0 / 255.0; }
      return current;
    };
    LightMixer limited(layout, { .maxCurrent = 3000U, .smoothing = milliseconds(0) });
    const double current = getCurrent(limited.mix(makeFilm(white), Clock::now()));
    expect((current <= 3000.0) && (current > 2900.0), std::format("full white draws {} mA", current));
    const std::vector<Rgb> orange = limited.mix(makeFilm({ .red = 255U, .green = 188U }), Clock::now());
    expect((getCurrent(orange) <= 3000.0) && (orange[0] == orange[89]), "another colour under the limit");

    LightMixer starved({ .top = 10U }, { .maxCurrent = 5U, .smoothing = milliseconds(0) });
    expect(starved.mix(makeFilm(white), Clock::now())[0] == black, "a limit below the chips' own current");
  }

  std::expected<Options, std::string> parse(std::vector<std::string> arguments) {
    std::vector<char*> pointers;
    pointers.reserve(arguments.size());
    for(std::string& argument : arguments) { pointers.push_back(argument.data()); }
    return Options::parse(pointers);
  }

  void testOptions() {
    const std::expected<Options, std::string> options = parse({
        "--left=24",
        "--top=42",
        "--right=23",
        "--start=right",
        "--brightness=80",
        "--white=100,80,60",
        "--max-current=2500",
        "--smoothing=0",
        "/dev/board",
    });
    expect(options.has_value(), "every option");
    expect((options->layout.left == 24U) && (options->layout.top == 42U) && (options->layout.right == 23U) && options->layout.startsRight, "the layout");
    expect((options->light.brightness == 0.8) && (options->light.white == std::array{ 1.0, 0.8, 0.6 }), "the light");
    expect((options->light.maxCurrent == 2500U) && (options->light.smoothing == milliseconds(0)) && (options->device == "/dev/board"), "the rest");

    for(const std::string_view wrong : {
            "--left=",
            "--left=-1",
            "--left=256",
            "--left=4x",
            "--start=top",
            "--brightness=101",
            "--white=100,80",
            "--white=100,80,60,40",
            "--white=100,,60",
            "--smoothing=1s",
            "--unknown=1",
            "--top",
        }) {
      const std::expected<Options, std::string> result = parse({ "--top=10", std::string(wrong), "/dev/board" });
      expect(!result && result.error().contains(wrong), wrong);
    }
    expect(!parse({ "--top=10" }), "no device");
    expect(!parse({ "--top=10", "/dev/a", "/dev/b" }), "two devices");
    expect(!parse({ "/dev/board" }), "no LEDs");
    expect(!parse({ "--left=100", "--top=100", "--right=100", "/dev/board" }), "too many LEDs");
  }

  /// @brief A screen of one colour, which a test on another thread changes.
  class TestScreen final : public PictureSource {
  public:
    explicit TestScreen(const Rgb& first) :
      color(first) {}
    [[nodiscard]] std::optional<Picture> read() override {
      const std::scoped_lock lock(mutex);
      return makeFilm(color);
    }
    void show(const Rgb& next) {
      const std::scoped_lock lock(mutex);
      color = next;
    }

  private:
    std::mutex mutex;
    Rgb color;
  };

  /// @brief The LED board's end of a pseudo-terminal.
  class TestBoard final {
  public:
    TestBoard() :
      port(::posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC), "posix_openpt") {
      expect((::grantpt(port.get()) == 0) && (::unlockpt(port.get()) == 0), "pseudo-terminal");
      std::array<char, 64U> buffer{};
      expect(::ptsname_r(port.get(), buffer.data(), buffer.size()) == 0, "ptsname");
      name = buffer.data();
      // Held open, as the board's end reports an error while nobody has the other one.
      other = UniqueFd(::open(name.c_str(), O_RDWR | O_NOCTTY | O_CLOEXEC), name);
    }

    [[nodiscard]] const std::string& getName() const { return name; }
    void send(const Bytes& bytes) const { expect(::write(port.get(), bytes.data(), bytes.size()) == std::ssize(bytes), "write to the daemon"); }
    void unplug() {
      other.reset();
      port.reset();
    }

    /// @brief Waits for a whole frame of one LED.
    /// @return Its colour, or nothing when none came in time.
    [[nodiscard]] std::optional<Rgb> takeFrame(milliseconds timeout) const {
      Bytes frame;
      while(frame.size() < 9U) {
        pollfd wait{ .fd = port.get(), .events = POLLIN, .revents = 0 };
        if(::poll(&wait, 1U, static_cast<int>(timeout.count())) <= 0) {
          expect(frame.empty(), "half a frame came");
          return std::nullopt;
        }
        std::array<uint8_t, 9U> bytes{};
        const ssize_t count = ::read(port.get(), bytes.data(), bytes.size() - frame.size());
        expect(count > 0, "read from the daemon");
        frame.insert(frame.end(), bytes.begin(), bytes.begin() + count);
      }
      const Rgb color{ .red = frame[4], .green = frame[5], .blue = frame[6] };
      expect(frame == LedProtocol::encode(std::array{ color }), "a whole frame");
      return color;
    }

  private:
    UniqueFd port;
    UniqueFd other;
    std::string name;
  };

  /// @brief Runs a daemon for one LED while `script` plays the board.
  void runDaemon(TestScreen& screen, TestBoard& board, const std::function<void()>& script) {
    LightMixer mixer({ .top = 1U }, atOnce);
    Daemon daemon(board.getName(), screen, mixer);
    std::exception_ptr failure;
    {
      const std::jthread player([&script, &failure] -> void {
        try {
          script();
        } catch(...) { failure = std::current_exception(); }
        ::kill(::getpid(), SIGTERM);
      });
      daemon.run();
    }
    if(failure) { std::rethrow_exception(failure); }
  }

  void testDaemon() {
    TestScreen screen(red);
    TestBoard board;
    runDaemon(screen, board, [&screen, &board] -> void {
      expect(!board.takeFrame(milliseconds(300)), "nothing is sent before the greeting");
      board.send({ 0x52U, 0x01U, 0x78U });
      expect(board.takeFrame(milliseconds(300)) == red, "the first frame");
      screen.show(green);
      expect(!board.takeFrame(milliseconds(60)), "nothing is sent before the answer");
      board.send({ shownByte });
      expect(board.takeFrame(milliseconds(300)) == green, "the next frame");

      board.send({ refusedByte });
      expect(board.takeFrame(milliseconds(300)) == green, "a refused frame is sent again");
      expect(board.takeFrame(milliseconds(300)) == green, "and so is one without an answer");

      board.send({ shownByte });
      const Clock::time_point start = Clock::now();
      expect(board.takeFrame(milliseconds(2000)) == green, "an unchanged frame is kept up");
      expect((Clock::now() - start) > milliseconds(700), "but not sent all the time");
      board.send({ shownByte });

      board.send({ 0x52U, 0x01U, 0x78U });
      expect(board.takeFrame(milliseconds(300)) == green, "a board that restarted gets its frame back");
    });
  }

  void testDaemonSpeed() {
    TestScreen screen(red);
    TestBoard board;
    runDaemon(screen, board, [&screen, &board] -> void {
      board.send({ 0x52U, 0x01U, 0x78U });
      const Clock::time_point start = Clock::now();
      for(uint32_t i = 0U; i < 30U; i++) {
        expect(board.takeFrame(milliseconds(300)) == (((i % 2U) == 0U) ? red : green), "each picture is shown");
        screen.show(((i % 2U) == 0U) ? green : red);
        board.send({ shownByte });
      }
      const Clock::duration taken = Clock::now() - start;
      expect((taken > milliseconds(900)) && (taken < milliseconds(1300)), "thirty pictures take a second");
    });
  }

  void testDaemonLosesItsBoard() {
    TestScreen screen(red);
    TestBoard board;
    runDaemon(screen, board, [&board] -> void {
      std::this_thread::sleep_for(milliseconds(50));
      board.unplug();
      // Long enough for the daemon to end by itself: were it still there, SIGTERM would end it.
      std::this_thread::sleep_for(milliseconds(200));
    });
  }

  void expectRefusal(const Bytes& greeting, std::string_view message) {
    TestScreen screen(red);
    TestBoard board;
    LightMixer mixer({ .left = 50U, .top = 50U }, atOnce);
    Daemon daemon(board.getName(), screen, mixer);
    board.send(greeting);
    expectThrow([&daemon] -> void { daemon.run(); }, message);
  }
} // namespace

int main() {
  try {
    testFrameIsPacked();
    testRepliesAreRead();
    testZonesFollowTheStrip();
    testEveryZoneIsInside();
    testBarsAreFound();
    testBarsNeedBothEdges();
    testLightFollowsTheEdges();
    testLightIsLinear();
    testLightIsSmoothed();
    testLightSettings();
    testCurrentIsLimited();
    testOptions();
    expectRefusal({ 0x52U, 0x02U, 0x78U }, "speaks version 2");
    expectRefusal({ 0x52U, 0x01U, 0x63U }, "99 LEDs at most");
    expectRefusal({}, "does not answer");
    testDaemon();
    testDaemonSpeed();
    testDaemonLosesItsBoard();
    std::cout << "all passed\n";
    return EXIT_SUCCESS;
  } catch(const std::exception& error) {
    std::cerr << "FAILED " << error.what() << '\n';
    return EXIT_FAILURE;
  }
}
