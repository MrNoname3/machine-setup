#pragma once
#include <cstdint>
#include <filesystem>
#include <vector>

#include "ledProtocol.hpp"
#include "lightMixer.hpp"
#include "pictureSource.hpp"
#include "uniqueFd.hpp"

/// @brief Keeps the LED strip showing the screen's edges.
/// @details A frame goes out only after the board answered the one before: it cannot receive while
/// it writes to the strip. The board darkens the strip by itself once no frame comes.
class Daemon final {
public:
  /// @brief How often the screen is read.
  static constexpr std::chrono::microseconds framePeriod{ 33333 };
  /// @brief How long a board that has just been opened may take to greet.
  static constexpr std::chrono::milliseconds startTimeout{ 3000 };
  /// @brief After this long without an answer, the next frame goes out all the same.
  static constexpr std::chrono::milliseconds replyTimeout{ 100 };
  /// @brief How often an unchanged frame is sent again, for the board to keep it up.
  static constexpr std::chrono::milliseconds keepAlive{ 1000 };
  /// @brief After this long without an answer the board is given up.
  static constexpr std::chrono::milliseconds silenceLimit{ 5000 };

  /// @brief Opens the port. Blocks SIGTERM and SIGINT, which end `run`, for the calling thread.
  /// @param serialDevice The board's serial port.
  /// @param pictureSource The screen; has to outlive the daemon.
  /// @param lightMixer What turns it into light; has to outlive the daemon.
  Daemon(const std::filesystem::path& serialDevice, PictureSource& pictureSource, LightMixer& lightMixer);

  /// @brief Runs until a signal ends it or the board is unplugged.
  /// @throws std::runtime_error when the board does not answer or does not suit the strip.
  void run();

private:
  enum class State : uint8_t {
    starting, // No greeting yet.
    waiting,  // A frame is out, its answer is not here.
    idle,
  };

  [[nodiscard]] bool readSerial(Clock::time_point now);
  void onReply(const LedReply& reply, Clock::time_point now);
  void onTick(Clock::time_point now);
  void send(const std::vector<Rgb>& colors, Clock::time_point now);

  UniqueFd signals;
  UniqueFd ticks;
  UniqueFd serial;
  PictureSource& source;
  LightMixer& mixer;
  LedReplyReader reader;
  State state = State::starting;
  std::vector<Rgb> shown; // What the board last confirmed; empty when that is not known.
  std::vector<Rgb> sent;
  Clock::time_point sentAt;
  Clock::time_point answeredAt;
  bool wasRefused = false;
};
