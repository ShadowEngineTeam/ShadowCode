#include "GitHttp.h"

#include <jni.h>

static JavaVM *machine = nullptr;
static jclass http = nullptr;

static GitAnswer request(const std::string &url, const std::string &type, const std::string &body, const std::string &token)
{
	JNIEnv *java = nullptr;
	const bool isKnown = machine->GetEnv(reinterpret_cast<void **>(&java), JNI_VERSION_1_6) == JNI_OK;
	if (!isKnown && machine->AttachCurrentThread(&java, nullptr) != JNI_OK)
		return {};

	java->PushLocalFrame(8);
	jbyteArray sent = java->NewByteArray(static_cast<jsize>(body.size()));
	GitAnswer answer;
	if (sent != nullptr)
	{
		java->SetByteArrayRegion(sent, 0, static_cast<jsize>(body.size()), reinterpret_cast<const jbyte *>(body.data()));
		jmethodID method = java->GetStaticMethodID(http, "request", "(Ljava/lang/String;Ljava/lang/String;[BLjava/lang/String;)[B");
		auto got = static_cast<jbyteArray>(java->CallStaticObjectMethod(http, method, java->NewStringUTF(url.c_str()), java->NewStringUTF(type.c_str()), sent, java->NewStringUTF(token.c_str())));
		// The status is in front of the body
		if (!java->ExceptionCheck() && got != nullptr)
		{
			const jsize size = java->GetArrayLength(got);
			std::string all(static_cast<size_t>(size), '\0');
			java->GetByteArrayRegion(got, 0, size, reinterpret_cast<jbyte *>(&all[0]));
			answer.status = static_cast<unsigned char>(all[0]) << 8 | static_cast<unsigned char>(all[1]);
			answer.body = all.substr(2);
		}
	}
	// It could be out of memory
	java->ExceptionClear();
	java->PopLocalFrame(nullptr);
	if (!isKnown)
		machine->DetachCurrentThread();

	return answer;
}

extern "C" JNIEXPORT void JNICALL Java_org_shadowengineteam_shadowcode_GitHttp_prepare(JNIEnv *java, jclass own)
{
	java->GetJavaVM(&machine);
	http = static_cast<jclass>(java->NewGlobalRef(own));
	gitRequest = request;
}
