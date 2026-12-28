#pragma once
#include <cstdint>
#include <span>

#include "uniqueFd.hpp"

/// @brief Something that can press keys.
class KeySink {
public:
  KeySink() = default;
  virtual ~KeySink() = default;
  KeySink(const KeySink&) = delete;
  KeySink& operator=(const KeySink&) = delete;
  KeySink(KeySink&&) = delete;
  KeySink& operator=(KeySink&&) = delete;

  /// @brief Presses the keys in order, then releases them in reverse.
  virtual void press(std::span<const uint16_t> keys) = 0;
};

/// @brief A virtual keyboard made through the kernel's uinput.
class UinputKeyboard final : public KeySink {
public:
  UinputKeyboard();
  void press(std::span<const uint16_t> keys) override;

private:
  void send(uint16_t key, bool isDown) const;

  UniqueFd device; // Closing it removes the keyboard.
};
