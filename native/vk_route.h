#ifndef WALONE_VK_ROUTE_H
#define WALONE_VK_ROUTE_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#ifdef __ANDROID__
typedef int64_t walone_network_t;  // Network.getNetworkHandle()
#else
typedef int32_t walone_network_t;  // Индекс интерфейса
#endif

// Возвращает исходный порт локальной пары или 0 при отказе.
// При confirm первым байтом приходит результат TCP: 1 — готов,
// 2 — адрес недоступен, 0 — ошибка интерфейса или привязки.
int32_t walone_vk_relay(int32_t port, walone_network_t index, const char* ipv4, int32_t confirm);

#if defined(__ANDROID__) || defined(__APPLE__)
// Только локальный тестовый сервер в отладочной сборке.
int32_t walone_vk_test_relay(int32_t port, walone_network_t index, int32_t destination);
#endif

#ifdef _WIN32
int32_t walone_vk_interface(void);
#endif

#ifdef __cplusplus
}
#endif
#endif
