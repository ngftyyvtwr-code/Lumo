# ---- ML Kit / Firebase Components ----
# ML Kit 在启动时通过 AndroidManifest 的 meta-data 类名，用反射实例化
# ComponentRegistrar（必须有无参构造）。Flutter release 默认开启 R8 full mode，
# 会改写这些无参构造，启动日志报：
#   ComponentDiscovery: Could not instantiate ...TextRegistrar
#   Caused by: java.lang.NoSuchMethodException: <init> []
# 导致注册表为空，FocusCaptureService 创建 OCR 客户端时 MlKitContext.get() 返回 null → NPE。
# 这里显式保留所有 ComponentRegistrar 及其无参构造，并保留 ML Kit 运行期反射用到的类。
-keep class * implements com.google.firebase.components.ComponentRegistrar {
    <init>();
}
-keep class com.google.mlkit.** { *; }