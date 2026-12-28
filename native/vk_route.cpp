#include "vk_route.h"

#include <climits>
#include <thread>
#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#else
#ifdef __ANDROID__
#include <android/multinetwork.h>
#endif
#include <arpa/inet.h>
#include <fcntl.h>
#include <net/if.h>
#include <sys/socket.h>
#include <unistd.h>
#include <cerrno>
using SOCKET = int;
constexpr int INVALID_SOCKET = -1;
static void closesocket(int fd) { close(fd); }
#endif

namespace {
#ifdef __ANDROID__
constexpr int sendFlags = MSG_NOSIGNAL;
#else
constexpr int sendFlags = 0;
#endif
struct Handle {
  Handle() : fd(socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)) {}
  explicit Handle(SOCKET value) : fd(value) {}
  Handle(const Handle&) = delete;
  Handle& operator=(const Handle&) = delete;
  SOCKET fd;
  ~Handle() { if (fd != INVALID_SOCKET) closesocket(fd); }
};

#ifdef _WIN32
bool physical(ULONG index) {
  MIB_IF_ROW2 row{};
  row.InterfaceIndex = index;
  return GetIfEntry2(&row) == NO_ERROR && row.OperStatus == IfOperStatusUp &&
         row.InterfaceAndOperStatusFlags.HardwareInterface &&
         (row.Type == IF_TYPE_ETHERNET_CSMACD || row.Type == IF_TYPE_IEEE80211);
}
#endif

// Привязка обязательна до connect. Повторного соединения без неё нет.
bool dial(SOCKET fd, walone_network_t index, const sockaddr_in& address,
          SOCKET client, bool confirm, char& status) {
#ifdef _WIN32
  if (!physical(index)) return false;
  DWORD value = htonl(index), bound = 0;
  int length = sizeof(bound);
  if (setsockopt(fd, IPPROTO_IP, IP_UNICAST_IF, reinterpret_cast<char*>(&value), sizeof(value)) ||
      getsockopt(fd, IPPROTO_IP, IP_UNICAST_IF, reinterpret_cast<char*>(&bound), &length) ||
      bound != static_cast<DWORD>(index)) return false;
  u_long nonblocking = 1;
  if (ioctlsocket(fd, FIONBIO, &nonblocking)) return false;
#elif defined(__ANDROID__)
  socklen_t length = sizeof(int);
  if (android_setsocknetwork(static_cast<net_handle_t>(index), fd) != 0 ||
      fcntl(fd, F_SETFL, O_NONBLOCK)) return false;
#else
  int bound = 0;
  socklen_t length = sizeof(bound);
  if (setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, sizeof(index)) ||
      getsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &bound, &length) || bound != index ||
      fcntl(fd, F_SETFL, O_NONBLOCK)) return false;
#endif
  status = 2;
  if (connect(fd, reinterpret_cast<const sockaddr*>(&address), sizeof(address))) {
#ifdef _WIN32
    if (WSAGetLastError() != WSAEWOULDBLOCK) return false;
#else
    if (errno != EINPROGRESS) return false;
#endif
    // До подтверждения CONNECT клиент молчит. Закрытие локальной пары
    // при повторной проверке должно прервать и незавершённый connect.
    fd_set pending, failed, cancelled;
    FD_ZERO(&cancelled);
    if (confirm) FD_SET(client, &cancelled);
    FD_ZERO(&pending);
    FD_SET(fd, &pending);
    failed = pending;
    timeval timeout{7, 0};
    int error = 0;
    const int limit = static_cast<int>((client > fd ? client : fd) + 1);
    if (select(limit, confirm ? &cancelled : nullptr, &pending, &failed, &timeout) <= 0 ||
        (confirm && FD_ISSET(client, &cancelled)) ||
        getsockopt(fd, SOL_SOCKET, SO_ERROR, reinterpret_cast<char*>(&error), &length) ||
        error != 0) return false;
  }
#ifdef _WIN32
  nonblocking = 0;
  return ioctlsocket(fd, FIONBIO, &nonblocking) == 0;
#else
  return fcntl(fd, F_SETFL, 0) == 0;
#endif
}

bool prepare(SOCKET fd) {
#ifdef _WIN32
  DWORD timeout = 30000;
#else
  if (fd >= FD_SETSIZE) return false;
#ifndef __ANDROID__
  int yes = 1;
  if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes))) return false;
#endif
  timeval timeout{30, 0};
#endif
  return !setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO,
                     reinterpret_cast<char*>(&timeout), sizeof(timeout));
}

bool forwardBytes(SOCKET from, SOCKET to) {
  char bytes[32768];
  const auto count = recv(from, bytes, sizeof(bytes), 0);
  for (int offset = 0; offset < count;) {
    const auto sent = send(to, bytes + offset, count - offset, sendFlags);
    if (sent <= 0) return false;
    offset += static_cast<int>(sent);
  }
  return count > 0;
}

void relay(SOCKET client, walone_network_t index, sockaddr_in address, bool confirm) {
  Handle local{client}, remote;
  if (!prepare(client)) return;
  char status = 0;
  if (remote.fd != INVALID_SOCKET && prepare(remote.fd) &&
      dial(remote.fd, index, address, client, confirm, status)) status = 1;
  if (confirm && send(client, &status, 1, sendFlags) != 1) return;
  if (status != 1) return;
  for (;;) {
    fd_set read;
    FD_ZERO(&read);
    FD_SET(client, &read);
    FD_SET(remote.fd, &read);
    timeval idle{90, 0};
    const int limit = static_cast<int>((client > remote.fd ? client : remote.fd) + 1);
    if (select(limit, &read, nullptr, nullptr, &idle) <= 0) return;
    if (FD_ISSET(client, &read) && !forwardBytes(client, remote.fd)) return;
    if (FD_ISSET(remote.fd, &read) && !forwardBytes(remote.fd, client)) return;
  }
}
}  // namespace

#ifdef _WIN32
int32_t walone_vk_interface() {
  PMIB_IPFORWARD_TABLE2 routes = nullptr;
  if (GetIpForwardTable2(AF_INET, &routes) != NO_ERROR) return 0;
  ULONG best = ULONG_MAX, index = 0;
  for (ULONG i = 0; i < routes->NumEntries; ++i) {
    const auto& route = routes->Table[i];
    if (route.DestinationPrefix.PrefixLength || !physical(route.InterfaceIndex)) continue;
    MIB_IPINTERFACE_ROW row{};
    row.Family = AF_INET;
    row.InterfaceIndex = route.InterfaceIndex;
    if (!GetIpInterfaceEntry(&row) && row.Metric + route.Metric < best) {
      best = row.Metric + route.Metric;
      index = row.InterfaceIndex;
    }
  }
  FreeMibTable(routes);
  return static_cast<int32_t>(index);
}
#endif

static int32_t startRelay(int32_t port, walone_network_t index, const char* ipv4, int32_t confirm, uint16_t destination) {
  if (port <= 0 || port > 65535 || index <= 0) return 0;
  sockaddr_in target{}, local{};
  target.sin_family = local.sin_family = AF_INET;
  target.sin_port = htons(destination);
  if (inet_pton(AF_INET, ipv4, &target.sin_addr) != 1) return 0;
  local.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  local.sin_port = htons(static_cast<uint16_t>(port));
  Handle client;
  socklen_t size = sizeof(local);
  if (client.fd == INVALID_SOCKET ||
      connect(client.fd, reinterpret_cast<sockaddr*>(&local), sizeof(local)) ||
      getsockname(client.fd, reinterpret_cast<sockaddr*>(&local), &size)) return 0;
  try {
    std::thread(relay, client.fd, index, target, confirm != 0).detach();
    client.fd = INVALID_SOCKET;
    return ntohs(local.sin_port);
  } catch (...) {
    return 0;
  }
}

int32_t walone_vk_relay(int32_t port, walone_network_t index, const char* ipv4, int32_t confirm) {
  return startRelay(port, index, ipv4, confirm, 443);
}

#if defined(__ANDROID__) || defined(__APPLE__)
int32_t walone_vk_test_relay(int32_t port, walone_network_t index, int32_t destination) {
#if defined(NDEBUG) && !defined(DEBUG)
  return 0;
#else
  if (destination <= 0 || destination > 65535) return 0;
#ifndef __ANDROID__
  index = static_cast<int32_t>(if_nametoindex("lo0"));
#endif
  return startRelay(port, index, "127.0.0.1", 1, static_cast<uint16_t>(destination));
#endif
}
#endif
