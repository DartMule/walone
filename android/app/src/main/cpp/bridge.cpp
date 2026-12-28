#include <jni.h>
#include "vk_route.h"

extern "C" JNIEXPORT jint JNICALL
Java_dev_soyjanks_walone_VkRouteBridge_relay(JNIEnv* env, jobject, jint port,
    jlong network, jstring address, jboolean confirm, jint testPort) {
  if (testPort) return walone_vk_test_relay(port, network, testPort);
  const char* ip = env->GetStringUTFChars(address, nullptr);
  if (!ip) return 0;
  const int result = walone_vk_relay(port, network, ip, confirm);
  env->ReleaseStringUTFChars(address, ip);
  return result;
}
