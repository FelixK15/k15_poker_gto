#pragma once

#include <string>

#include <grpcpp/grpcpp.h>

namespace gto::server {

/// Checks the password every call has to carry as the metadata entry
/// "authorization: Bearer <password>".
class Auth {
 public:
  /// An empty password turns the check off.
  explicit Auth(std::string password) : password_(std::move(password)) {}

  bool required() const noexcept { return !password_.empty(); }

  /// OK, or UNAUTHENTICATED with a message for the caller.
  grpc::Status check(const grpc::ServerContext& context) const;

 private:
  std::string password_;
};

}  // namespace gto::server
