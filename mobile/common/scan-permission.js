// 扫码相机权限处理（纯 JS、环境守卫，兼容 App WebView 与 Node 测试）
// 背景：Android 只有在 AndroidManifest.xml 声明 CAMERA 且通过运行时授权后才弹出授权框；
// 若用户点过“不再询问”（deniedAlways），系统不再弹窗，需要引导去系统应用设置开启。

function resolvePlus(plusOverride) {
  if (plusOverride) return plusOverride;
  if (typeof globalThis !== "undefined" && globalThis.plus) return globalThis.plus;
  if (typeof window !== "undefined" && window.plus) return window.plus;
  return null;
}

export function requestCameraPermission(plusOverride) {
  const plusObj = resolvePlus(plusOverride);
  if (!plusObj || !plusObj.android || typeof plusObj.android.requestPermissions !== "function") {
    // 非 App 原生环境（如 H5 浏览器）：交由 uni.scanCode 自身处理
    return Promise.resolve({ granted: true, permanentlyDenied: false });
  }

  return new Promise((resolve) => {
    let settled = false;
    const finish = (result) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(result);
    };
    const timer = setTimeout(() => {
      finish({ granted: false, permanentlyDenied: false, timedOut: true });
    }, 15000);

    try {
      plusObj.android.requestPermissions(
        ["android.permission.CAMERA"],
        (event) => {
          const granted = Array.isArray(event?.granted) ? event.granted.length : 0;
          const deniedPresent = Array.isArray(event?.deniedPresent) ? event.deniedPresent.length : 0;
          const deniedAlways = Array.isArray(event?.deniedAlways) ? event.deniedAlways.length : 0;
          if (granted > 0 || (deniedPresent === 0 && deniedAlways === 0)) {
            finish({ granted: true, permanentlyDenied: false });
          } else if (deniedAlways > 0) {
            finish({ granted: false, permanentlyDenied: true });
          } else {
            finish({ granted: false, permanentlyDenied: false });
          }
        },
        (err) => {
          finish({
            granted: false,
            permanentlyDenied: false,
            error: String(err?.message || err || "权限请求失败"),
          });
        }
      );
    } catch (err) {
      finish({
        granted: false,
        permanentlyDenied: false,
        error: String(err?.message || err || "权限调用异常"),
      });
    }
  });
}

// 跳转本应用的系统设置页（用于“不再询问”权限被永久拒绝后的引导）
export function openAppSettings(plusOverride) {
  const plusObj = resolvePlus(plusOverride);
  if (!plusObj || !plusObj.android) return false;
  try {
    const android = plusObj.android;
    const activity = android.runtimeMainActivity();
    if (!activity) return false;
    const Intent = android.importClass("android.content.Intent");
    const Uri = android.importClass("android.net.Uri");
    const pkgName = android.invoke(activity, "getPackageName") || "cn.taskflow.mobile";
    const uri = android.invoke(Uri, "parse", `package:${pkgName}`);
    const intent = android.newObject(Intent, "android.settings.APPLICATION_DETAILS_SETTINGS", uri);
    android.invoke(activity, "startActivity", intent);
    return true;
  } catch {
    return false;
  }
}

export function isScanCancel(err) {
  const text = String(err?.errMsg || err?.message || "").toLowerCase();
  return text.includes("cancel");
}

export function cameraDeniedMessage(permanentlyDenied) {
  if (permanentlyDenied) {
    return "相机权限已被设为不再询问，请前往系统设置开启后重试。";
  }
  return "未获得相机权限，无法扫码。请点“扫码填入”重新授权。";
}
