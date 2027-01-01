#include "daemon.hpp"

#include <fcntl.h>
#include <poll.h>
#include <sys/signalfd.h>
#include <sys/timerfd.h>
#include <termios.h>

#include <array>
#include <cerrno>
#include <csignal>
#include <cstddef>
#include <format>
#include <iostream>
#include <optional>
#include <span>
#include <stdexcept>
#include <string>
#include <system_error>

namespace {
  constexpr speed_t boardSpeed = B500000;

  [[noreturn]] void throwErrno(const std::string& what) {
    throw std::system_error(errno, std::generic_category(), what);
  }

  UniqueFd openSignals() {
    sigset_t handled{};
    sigemptyset(&handled);
    for(const int signal : std::array{ SIGTERM, SIGINT }) { sigaddset(&handled, signal); }
    const int error = ::pthread_sigmask(SIG_BLOCK, &handled, nullptr);
    if(error != 0) { throw std::system_error(error, std::generic_category(), "pthread_sigmask"); }
    return { ::signalfd(-1, &handled, SFD_CLOEXEC | SFD_NONBLOCK), "signalfd" };
  }

  UniqueFd openTicks() {
    UniqueFd timer(::timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC | TFD_NONBLOCK), "timerfd");
    const timespec period{ .tv_sec = 0, .tv_nsec = std::chrono::nanoseconds(Daemon::framePeriod).count() };
    const itimerspec schedule{ .it_interval = period, .it_value = period };
    if(::timerfd_settime(timer.get(), 0, &schedule, nullptr) < 0) { throwErrno("timerfd"); }
    return timer;
  }

  UniqueFd openSerial(const std::filesystem::path& device) {
    UniqueFd port(::open(device.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC), device.string());
    termios settings{};
    if(::tcgetattr(port.get(), &settings) < 0) { throwErrno(device.string()); }
    ::cfmakeraw(&settings);
    settings.c_cflag |= static_cast<tcflag_t>(CREAD | CLOCAL);
    if((::cfsetspeed(&settings, boardSpeed) < 0) || (::tcsetattr(port.get(), TCSAFLUSH, &settings) < 0)) {
      throwErrno(device.string());
    }
    // tcsetattr succeeds when any of the settings took effect, so the speed is read back.
    if((::tcgetattr(port.get(), &settings) < 0) || (::cfgetospeed(&settings) != boardSpeed)) {
      throw std::runtime_error(device.string() + ": the port does not take 500000 baud");
    }
    return port;
  }
} // namespace

Daemon::Daemon(const std::filesystem::path& serialDevice, PictureSource& pictureSource, LightMixer& lightMixer) :
  signals(openSignals()),
  ticks(openTicks()),
  serial(openSerial(serialDevice)),
  source(pictureSource),
  mixer(lightMixer),
  answeredAt(Clock::now()) {}

void Daemon::run() {
  std::array waits = std::to_array<pollfd>({
      { .fd = serial.get(), .events = POLLIN, .revents = 0 },
      { .fd = ticks.get(), .events = POLLIN, .revents = 0 },
      { .fd = signals.get(), .events = POLLIN, .revents = 0 },
  });
  while(true) {
    if(::poll(waits.data(), waits.size(), -1) < 0) {
      if(errno == EINTR) { continue; }
      throwErrno("poll");
    }
    if(waits[2].revents != 0) {
      signalfd_siginfo info{};
      if(::read(signals.get(), &info, sizeof(info)) != static_cast<ssize_t>(sizeof(info))) { throwErrno("signalfd"); }
      return;
    }
    const Clock::time_point now = Clock::now();
    if((waits[0].revents != 0) && !readSerial(now)) {
      std::cerr << "the board is gone\n";
      return;
    }
    if(waits[1].revents != 0) {
      uint64_t missed = 0U; // Ticks that passed meanwhile are not made up for.
      if(::read(ticks.get(), &missed, sizeof(missed)) > 0) { onTick(now); }
    }
  }
}

bool Daemon::readSerial(Clock::time_point now) {
  std::array<uint8_t, 64U> bytes{};
  const ssize_t count = ::read(serial.get(), bytes.data(), bytes.size());
  if(count < 0) { return (errno == EAGAIN) || (errno == EINTR); }
  for(const uint8_t byte : std::span(bytes).first(static_cast<size_t>(count))) {
    const std::optional<LedReply> reply = reader.onByte(byte);
    if(reply) { onReply(*reply, now); }
  }
  return count > 0;
}

void Daemon::onReply(const LedReply& reply, Clock::time_point now) {
  answeredAt = now;
  state = State::idle;
  switch(reply.kind) {
    case LedReply::Kind::ready:
      if(reply.version != LedProtocol::version) {
        throw std::runtime_error(std::format("the board speaks version {} of the protocol, not {}", reply.version, LedProtocol::version));
      }
      if(reply.maxLeds < mixer.getLedCount()) {
        throw std::runtime_error(std::format("the board drives {} LEDs at most, the strip has {}", reply.maxLeds, mixer.getLedCount()));
      }
      shown.clear(); // It has just started, with a dark strip.
      break;
    case LedReply::Kind::shown:
      shown = sent;
      wasRefused = false;
      break;
    case LedReply::Kind::refused:
      shown.clear();
      if(!wasRefused) { std::cerr << "the board refused a frame\n"; }
      wasRefused = true;
      break;
  }
}

void Daemon::onTick(Clock::time_point now) {
  // A board that was not reset by the opening of its port does not greet, and may be sent frames.
  if((state == State::starting) && ((now - answeredAt) < startTimeout)) { return; }
  if((now - answeredAt) >= silenceLimit) { throw std::runtime_error("the board does not answer"); }
  if((state == State::waiting) && ((now - sentAt) < replyTimeout)) { return; }
  const std::vector<Rgb> colors = mixer.mix(source.read(), now);
  if((colors != shown) || ((now - sentAt) >= keepAlive)) { send(colors, now); }
}

void Daemon::send(const std::vector<Rgb>& colors, Clock::time_point now) {
  const std::vector<uint8_t> frame = LedProtocol::encode(colors);
  // A full buffer cuts the frame off; the board drops it, and its silence is noticed.
  if((::write(serial.get(), frame.data(), frame.size()) < 0) && (errno != EAGAIN)) { throwErrno("write to the board"); }
  sent = colors;
  sentAt = now;
  state = State::waiting;
}
