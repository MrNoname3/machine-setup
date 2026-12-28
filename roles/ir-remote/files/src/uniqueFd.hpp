#pragma once
#include <unistd.h>

#include <cerrno>
#include <string>
#include <system_error>
#include <utility>

/// @brief Owns a file descriptor and closes it.
class UniqueFd final {
public:
  UniqueFd() = default;

  /// @brief Takes over the descriptor a system call returned.
  /// @param descriptor The call's result; a negative one throws its errno.
  /// @param what What was being opened, for the error message.
  UniqueFd(int descriptor, const std::string& what) :
    fd(descriptor) {
    if(fd < 0) { throw std::system_error(errno, std::generic_category(), what); }
  }

  ~UniqueFd() { reset(); }

  UniqueFd(const UniqueFd&) = delete;
  UniqueFd& operator=(const UniqueFd&) = delete;
  UniqueFd(UniqueFd&& other) noexcept :
    fd(std::exchange(other.fd, -1)) {}
  UniqueFd& operator=(UniqueFd&& other) noexcept {
    if(this != &other) {
      reset();
      fd = std::exchange(other.fd, -1);
    }
    return *this;
  }

  [[nodiscard]] int get() const { return fd; }

  /// @brief Closes the descriptor now.
  void reset() {
    if(fd >= 0) { ::close(fd); }
    fd = -1;
  }

private:
  int fd = -1;
};
