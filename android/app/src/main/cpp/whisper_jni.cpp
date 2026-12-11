// The bridge between Transcriber.kt and whisper.cpp.
#include <jni.h>
#include <string>
#include <android/log.h>
#include "whisper.h"

#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, "NikxelWhisper", __VA_ARGS__)

struct Progress {
    JNIEnv *env;
    jobject listener;
    jmethodID method;
};

extern "C" {

JNIEXPORT jlong JNICALL
Java_com_nikxel_app_Whisper_init(JNIEnv *env, jobject, jstring path) {
    const char *p = env->GetStringUTFChars(path, nullptr);
    whisper_context_params cp = whisper_context_default_params();
    cp.use_gpu = false;
    whisper_context *ctx = whisper_init_from_file_with_params(p, cp);
    env->ReleaseStringUTFChars(path, p);
    return (jlong) ctx;
}

JNIEXPORT void JNICALL
Java_com_nikxel_app_Whisper_free(JNIEnv *, jobject, jlong ptr) {
    if (ptr) whisper_free((whisper_context *) ptr);
}

// Returns one "t0_ms\tt1_ms\ttext" line per segment; null when whisper failed.
JNIEXPORT jstring JNICALL
Java_com_nikxel_app_Whisper_run(JNIEnv *env, jobject, jlong ptr, jfloatArray samples, jint threads,
                                jstring language, jstring prompt, jobject listener) {
    auto *ctx = (whisper_context *) ptr;
    if (!ctx) return nullptr;
    jsize n = env->GetArrayLength(samples);
    jfloat *data = env->GetFloatArrayElements(samples, nullptr);
    const char *lang = env->GetStringUTFChars(language, nullptr);
    const char *init = env->GetStringUTFChars(prompt, nullptr);

    whisper_full_params p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    p.n_threads = threads;
    p.print_progress = false;
    p.print_realtime = false;
    p.print_timestamps = false;
    p.print_special = false;
    p.translate = false;
    p.no_context = true;
    p.suppress_blank = true;
    p.language = lang[0] ? lang : "auto";
    p.detect_language = false;
    if (init[0]) p.initial_prompt = init;

    Progress prog{env, listener, nullptr};
    if (listener) {
        prog.method = env->GetMethodID(env->GetObjectClass(listener), "onProgress", "(I)V");
        p.progress_callback_user_data = &prog;
        p.progress_callback = [](whisper_context *, whisper_state *, int percent, void *ud) {
            auto *g = (Progress *) ud;
            if (g->method) g->env->CallVoidMethod(g->listener, g->method, percent);
        };
    }

    int rc = whisper_full(ctx, p, data, n);
    env->ReleaseFloatArrayElements(samples, data, JNI_ABORT);
    env->ReleaseStringUTFChars(language, lang);
    env->ReleaseStringUTFChars(prompt, init);
    if (rc != 0) { LOGI("whisper_full failed: %d", rc); return nullptr; }

    std::string out;
    int count = whisper_full_n_segments(ctx);
    for (int i = 0; i < count; i++) {
        const char *text = whisper_full_get_segment_text(ctx, i);
        long long t0 = whisper_full_get_segment_t0(ctx, i) * 10LL;
        long long t1 = whisper_full_get_segment_t1(ctx, i) * 10LL;
        out += std::to_string(t0) + "\t" + std::to_string(t1) + "\t";
        for (const char *c = text; *c; c++) out += (*c == '\n' || *c == '\t') ? ' ' : *c;
        out += "\n";
    }
    // Whisper can emit a cut-off UTF-8 sequence, which NewStringUTF would abort on.
    jbyteArray bytes = env->NewByteArray((jsize) out.size());
    env->SetByteArrayRegion(bytes, 0, (jsize) out.size(), (const jbyte *) out.data());
    jclass strClass = env->FindClass("java/lang/String");
    jmethodID ctor = env->GetMethodID(strClass, "<init>", "([BLjava/lang/String;)V");
    jstring utf8 = env->NewStringUTF("UTF-8");
    return (jstring) env->NewObject(strClass, ctor, bytes, utf8);
}

}
