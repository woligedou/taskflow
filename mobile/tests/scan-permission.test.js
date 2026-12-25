import assert from "node:assert/strict";
import { test } from "node:test";
import {
  cameraDeniedMessage,
  isScanCancel,
  openAppSettings,
  requestCameraPermission,
} from "../common/scan-permission.js";

test("camera permission passes through in non-App environments", async () => {
  const res = await requestCameraPermission({});
  assert.deepEqual(res, { granted: true, permanentlyDenied: false });
});

test("camera permission resolves granted when system grants CAMERA", async () => {
  let requestedPerms = null;
  const mockPlus = {
    android: {
      requestPermissions(perms, ok) {
        requestedPerms = perms;
        ok({ granted: ["android.permission.CAMERA"], deniedPresent: [], deniedAlways: [] });
      },
    },
  };
  const res = await requestCameraPermission(mockPlus);
  assert.deepEqual(requestedPerms, ["android.permission.CAMERA"]);
  assert.equal(res.granted, true);
});

test("camera permission distinguishes temporary denial from never-ask denial", async () => {
  const tempMock = {
    android: {
      requestPermissions(perms, ok) {
        ok({ granted: [], deniedPresent: ["android.permission.CAMERA"], deniedAlways: [] });
      },
    },
  };
  const alwaysMock = {
    android: {
      requestPermissions(perms, ok) {
        ok({ granted: [], deniedPresent: [], deniedAlways: ["android.permission.CAMERA"] });
      },
    },
  };
  const temp = await requestCameraPermission(tempMock);
  const always = await requestCameraPermission(alwaysMock);
  assert.equal(temp.granted, false);
  assert.equal(temp.permanentlyDenied, false);
  assert.equal(always.granted, false);
  assert.equal(always.permanentlyDenied, true);
  assert.notEqual(cameraDeniedMessage(temp.permanentlyDenied), cameraDeniedMessage(always.permanentlyDenied));
});

test("camera permission handles callback error and openAppSettings intent safely", async () => {
  const errMock = {
    android: {
      requestPermissions(perms, ok, fail) { fail({ message: "Activity destroyed" }); },
    },
  };
  const res = await requestCameraPermission(errMock);
  assert.equal(res.granted, false);
  assert.equal(res.permanentlyDenied, false);

  let launchedAction = null;
  const setMock = {
    android: {
      runtimeMainActivity: () => ({}),
      importClass: (cls) => ({ __cls: cls }),
      invoke: (target, method, arg) => {
        if (method === "getPackageName") return "cn.taskflow.mobile";
        if (method === "parse") return "uri:" + arg;
        if (method === "startActivity") launchedAction = arg.action;
        return null;
      },
      newObject: (clsObj, action, uri) => ({ action, uri }),
    },
  };
  assert.equal(openAppSettings(setMock), true);
  assert.equal(launchedAction, "android.settings.APPLICATION_DETAILS_SETTINGS");
  assert.equal(openAppSettings({}), false);
});

test("isScanCancel ignores user-cancelled scans but reports real failures", () => {
  assert.equal(isScanCancel({ errMsg: "scanCode:fail cancel" }), true);
  assert.equal(isScanCancel({ message: "User Cancelled" }), true);
  assert.equal(isScanCancel({ errMsg: "scanCode:fail camera error" }), false);
  assert.equal(isScanCancel(undefined), false);
});
