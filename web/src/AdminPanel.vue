<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, reactive, ref, watch } from "vue";
import { ElMessageBox } from "element-plus";
import { ApiError } from "./auth.js";
import SubmitButton from "./effects/SubmitButton.vue";
import SkeletonShimmer from "./effects/SkeletonShimmer.vue";
import AnimatedNumber from "./effects/AnimatedNumber.vue";
import { playStaggerList } from "./effects/staggerList.js";
import { pushToast } from "./effects/toastBus.js";
import {
  fetchAdminProjectOverview,
  fetchAdminUsers,
  resetAdminUserPassword,
  updateAdminUserStatus,
} from "./workspace.js";

const props = defineProps({
  token: { type: String, required: true },
  currentUserId: { type: Number, required: true },
});
const emit = defineEmits(["back", "session-expired"]);

const activeTab = ref("users");
const search = reactive({ q: "", status: "ALL" });
const appliedSearch = ref({ q: "", status: "ALL" });
const userPage = ref(1);
const userTotal = ref(0);
const users = ref([]);
const usersLoading = ref(false);
const usersError = ref("");
const userActionError = ref("");
const busyUserId = ref(null);
const busyUserAction = ref("");
const overview = ref(null);
const overviewLoading = ref(false);
const overviewError = ref("");
const temporaryPassword = ref("");
const resetUsername = ref("");
const temporaryPasswordVisible = ref(false);
const resetRequiresRelogin = ref(false);
const copyFeedback = ref("");
const pageSize = 20;
let usersRequestId = 0;
let overviewRequestId = 0;
let sessionExpiredHandled = false;

const searchLength = computed(() => Array.from(search.q.normalize("NFC").trim()).length);

function errorText(failure) {
  if (failure instanceof ApiError) {
    if (failure.code === "ADMIN_REQUIRED") return "当前账号没有管理员权限。";
    if (failure.code === "LAST_ACTIVE_ADMIN") return "至少需要保留一名启用中的管理员。";
    if (failure.code === "ACCOUNT_DISABLED") return "已停用账号不能重置密码。";
    if (failure.code === "NOT_FOUND") return "目标账号或项目已不存在，请刷新后重试。";
    if (failure.code === "VALIDATION_ERROR") return "输入内容无效，请检查后重试。";
    if (failure.code === "DATABASE_UNAVAILABLE" || failure.code === "SERVICE_UNAVAILABLE") {
      return "管理员服务暂时不可用，请稍后重试。";
    }
    if (failure.code === "NETWORK_ERROR") return "无法连接电脑端服务，请检查网络后重试。";
  }
  return failure?.message || "请求未能完成，请稍后重试。";
}

function handleFailure(failure, target) {
  if (failure instanceof ApiError && failure.status === 401) {
    if (!sessionExpiredHandled) {
      sessionExpiredHandled = true;
      emit("session-expired");
    }
    return;
  }
  target.value = errorText(failure);
}

async function loadUsers(page = userPage.value) {
  const requestId = ++usersRequestId;
  usersLoading.value = true;
  usersError.value = "";
  try {
    const result = await fetchAdminUsers(props.token, {
      ...appliedSearch.value,
      page,
      size: pageSize,
    });
    if (requestId !== usersRequestId) return;
    users.value = result.items;
    userPage.value = result.page;
    userTotal.value = result.total;
  } catch (failure) {
    if (requestId !== usersRequestId) return;
    handleFailure(failure, usersError);
  } finally {
    if (requestId === usersRequestId) usersLoading.value = false;
  }
}

async function loadOverview() {
  const requestId = ++overviewRequestId;
  overviewLoading.value = true;
  overviewError.value = "";
  try {
    const result = await fetchAdminProjectOverview(props.token);
    if (requestId === overviewRequestId) overview.value = result;
  } catch (failure) {
    if (requestId !== overviewRequestId) return;
    handleFailure(failure, overviewError);
  } finally {
    if (requestId === overviewRequestId) overviewLoading.value = false;
  }
}

async function submitSearch() {
  if (searchLength.value > 64) {
    usersError.value = "搜索内容不能超过 64 个字符。";
    return;
  }
  appliedSearch.value = {
    q: search.q.normalize("NFC").trim(),
    status: search.status,
  };
  await loadUsers(1);
}

async function setStatusFilter(status) {
  search.status = status;
  await submitSearch();
}

async function refreshActiveTab() {
  if (activeTab.value === "users") await loadUsers();
  else await loadOverview();
}

async function changeUserStatus(user) {
  if (busyUserId.value !== null) return;
  const nextStatus = user.accountStatus === "ACTIVE" ? "DISABLED" : "ACTIVE";
  if (nextStatus === "DISABLED") {
    const isSelf = Number(user.id) === props.currentUserId;
    try {
      await ElMessageBox.confirm(
        isSelf
          ? "停用当前管理员会立即撤销此会话。"
          : "该账号的现有会话会立即失效，是否继续？",
        isSelf ? "停用当前账号？" : "停用账号？",
        { confirmButtonText: "停用", cancelButtonText: "取消", type: "warning" },
      );
    } catch {
      return;
    }
  }

  busyUserId.value = user.id;
  busyUserAction.value = "status";
  userActionError.value = "";
  try {
    await updateAdminUserStatus(props.token, user.id, nextStatus);
    if (nextStatus === "DISABLED" && Number(user.id) === props.currentUserId) {
      emit("session-expired");
      return;
    }
    await loadUsers();
  } catch (failure) {
    handleFailure(failure, userActionError);
  } finally {
    busyUserId.value = null;
    busyUserAction.value = "";
  }
}

async function resetUserPassword(user) {
  if (busyUserId.value !== null || user.accountStatus !== "ACTIVE") return;
  try {
    await ElMessageBox.confirm(
      `将为 ${user.username} 生成一次性临时密码，并撤销其现有会话。`,
      "重置账号密码？",
      { confirmButtonText: "重置密码", cancelButtonText: "取消", type: "warning" },
    );
  } catch {
    return;
  }

  busyUserId.value = user.id;
  busyUserAction.value = "reset";
  userActionError.value = "";
  try {
    const result = await resetAdminUserPassword(props.token, user.id);
    temporaryPassword.value = result.temporaryPassword;
    resetUsername.value = user.username;
    resetRequiresRelogin.value = Number(user.id) === props.currentUserId;
    copyFeedback.value = "";
    temporaryPasswordVisible.value = true;
    if (!resetRequiresRelogin.value) await loadUsers();
  } catch (failure) {
    handleFailure(failure, userActionError);
  } finally {
    busyUserId.value = null;
    busyUserAction.value = "";
  }
}

async function copyTemporaryPassword() {
  if (!temporaryPassword.value) return;
  try {
    if (!navigator.clipboard?.writeText) throw new Error("Clipboard unavailable.");
    await navigator.clipboard.writeText(temporaryPassword.value);
    copyFeedback.value = "已复制";
    pushToast("临时密码已复制到剪贴板。", { kind: "success" });
  } catch {
    copyFeedback.value = "自动复制不可用，请手动选择密码。";
  }
}

function playAdminEntrance() {
  void nextTick(() => {
    const root = document.querySelector(".admin-panel");
    if (root) {
      playStaggerList(root, ".overview-metric, .admin-search, .admin-table-wrap, .overview-projects-title", {
        duration: 320,
        stagger: 32,
        rise: 12,
        cap: 6,
      });
    }
  });
}
watch(activeTab, () => {
  playAdminEntrance();
});

function clearTemporaryPassword() {
  temporaryPassword.value = "";
  resetUsername.value = "";
  copyFeedback.value = "";
  const mustRelogin = resetRequiresRelogin.value;
  resetRequiresRelogin.value = false;
  if (mustRelogin) emit("session-expired");
}

function formatDate(value) {
  if (!value) return "从未";
  const timestamp = Date.parse(value);
  return Number.isFinite(timestamp)
    ? new Intl.DateTimeFormat("zh-CN", {
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
    }).format(new Date(timestamp))
    : value;
}

function projectStatusLabel(status) {
  return ({ ACTIVE: "进行中", ARCHIVED: "已归档", DELETED: "已删除" })[status] ?? status;
}

onMounted(() => {
  playAdminEntrance();
  void Promise.all([loadUsers(1), loadOverview()]);
});

onBeforeUnmount(() => {
  usersRequestId += 1;
  overviewRequestId += 1;
  temporaryPassword.value = "";
});
</script>

<template>
  <section class="admin-panel" aria-labelledby="admin-panel-title">
    <header class="admin-panel-heading">
      <div>
        <p class="eyebrow">ADMINISTRATION</p>
        <h1 id="admin-panel-title">管理后台</h1>
      </div>
      <el-button class="admin-back-button" text @click="emit('back')">
        返回工作区
      </el-button>
    </header>

    <div class="admin-toolbar">
      <el-radio-group
        v-pill-glider
        :model-value="activeTab"
        aria-label="管理后台视图"
        @change="activeTab = $event"
      >
        <el-radio-button value="users">用户管理</el-radio-button>
        <el-radio-button value="projects">项目总览</el-radio-button>
      </el-radio-group>
      <el-button
        class="admin-refresh-button"
        :loading="usersLoading || overviewLoading"
        :disabled="usersLoading || overviewLoading"
        @click="refreshActiveTab"
      >
        刷新
      </el-button>
    </div>

    <section v-if="activeTab === 'users'" class="admin-view" aria-label="用户管理">
      <form class="admin-search" @submit.prevent="submitSearch">
        <el-input
          v-model="search.q"
          aria-label="搜索用户名或昵称"
          placeholder="搜索用户名或昵称"
          clearable
          :disabled="usersLoading"
        />
        <el-select
          :model-value="search.status"
          aria-label="账号状态筛选"
          :disabled="usersLoading"
          @change="setStatusFilter"
        >
          <el-option label="全部账号" value="ALL" />
          <el-option label="启用中" value="ACTIVE" />
          <el-option label="已停用" value="DISABLED" />
        </el-select>
        <span class="admin-search-count" :class="{ over: searchLength > 64 }">
          {{ searchLength }} / 64
        </span>
        <SubmitButton variant="primary" native-type="submit" :loading="usersLoading" :error="usersError" :disabled="searchLength > 64">
          查询
        </SubmitButton>
      </form>

      <el-alert
        v-if="usersError || userActionError"
        class="admin-feedback"
        :title="usersError || userActionError"
        type="warning"
        :closable="true"
        show-icon
        @close="usersError = ''; userActionError = ''"
      />

      <div class="admin-table-wrap">
        <el-table
          v-loading="usersLoading"
          :data="users"
          row-key="id"
          empty-text="没有匹配的账号"
        >
          <el-table-column label="账号" min-width="190">
            <template #default="{ row }">
              <div class="admin-user-cell">
                <strong>{{ row.username }}</strong>
                <span>{{ row.nickname || "未设置昵称" }}</span>
              </div>
            </template>
          </el-table-column>
          <el-table-column label="角色" width="90">
            <template #default="{ row }">
              {{ row.role === "ADMIN" ? "管理员" : "成员" }}
            </template>
          </el-table-column>
          <el-table-column label="状态" width="110">
            <template #default="{ row }">
              <el-tag size="small" :type="row.accountStatus === 'ACTIVE' ? 'success' : 'info'">
                {{ row.accountStatus === "ACTIVE" ? "启用中" : "已停用" }}
              </el-tag>
              <span v-if="row.mustChangePassword" class="admin-must-change">需改密</span>
            </template>
          </el-table-column>
          <el-table-column label="最近登录" min-width="150">
            <template #default="{ row }">{{ formatDate(row.lastLoginAt) }}</template>
          </el-table-column>
          <el-table-column label="操作" min-width="180" fixed="right">
            <template #default="{ row }">
              <div class="admin-user-actions">
                <el-button
                  text
                  size="small"
                  :type="row.accountStatus === 'ACTIVE' ? 'danger' : 'primary'"
                  :loading="busyUserId === row.id && busyUserAction === 'status'"
                  :disabled="busyUserId !== null"
                  @click="changeUserStatus(row)"
                >
                  {{ row.accountStatus === "ACTIVE" ? "停用" : "启用" }}
                </el-button>
                <el-button
                  text
                  size="small"
                  :loading="busyUserId === row.id && busyUserAction === 'reset'"
                  :disabled="busyUserId !== null || row.accountStatus !== 'ACTIVE'"
                  @click="resetUserPassword(row)"
                >
                  重置密码
                </el-button>
              </div>
            </template>
          </el-table-column>
        </el-table>
      </div>
      <el-pagination
        v-if="userTotal > pageSize"
        class="admin-pagination"
        :current-page="userPage"
        :page-size="pageSize"
        :total="userTotal"
        layout="prev, pager, next, total"
        @current-change="loadUsers"
      />
    </section>

    <section v-else class="admin-view" aria-label="项目总览">
      <el-alert
        v-if="overviewError"
        class="admin-feedback"
        :title="overviewError"
        type="warning"
        :closable="true"
        show-icon
        @close="overviewError = ''"
      />
      <div v-if="overviewLoading && !overview" class="admin-overview-loading">
        <SkeletonShimmer variant="cards" :rows="4" />
      </div>
      <template v-else-if="overview">
        <div class="overview-counts">
          <div v-spotlight="{ tilt: 3, intensity: 1, size: 240 }" class="overview-metric">
            <span>全部项目</span>
            <strong><AnimatedNumber :value="overview.counts.total" :duration="520" /></strong>
          </div>
          <div v-spotlight="{ tilt: 3, intensity: 1, size: 240 }" class="overview-metric">
            <span>进行中</span>
            <strong><AnimatedNumber :value="overview.counts.active" :duration="520" /></strong>
          </div>
          <div v-spotlight="{ tilt: 3, intensity: 1, size: 240 }" class="overview-metric">
            <span>已归档</span>
            <strong><AnimatedNumber :value="overview.counts.archived" :duration="520" /></strong>
          </div>
          <div v-spotlight="{ tilt: 3, intensity: 1, size: 240 }" class="overview-metric">
            <span>已删除</span>
            <strong><AnimatedNumber :value="overview.counts.deleted" :duration="520" /></strong>
          </div>
        </div>
        <h2 class="overview-projects-title">最近更新</h2>
        <div class="admin-table-wrap">
          <el-table :data="overview.projects" row-key="id" empty-text="暂无项目">
            <el-table-column label="项目" min-width="190">
              <template #default="{ row }">
                <div class="admin-user-cell">
                  <strong>{{ row.name }}</strong>
                  <span>{{ projectStatusLabel(row.status) }}</span>
                </div>
              </template>
            </el-table-column>
            <el-table-column label="负责人" min-width="140">
              <template #default="{ row }">
                {{ row.owner?.nickname || row.owner?.username || "未知" }}
              </template>
            </el-table-column>
            <el-table-column prop="memberCount" label="成员" width="90" />
            <el-table-column prop="taskCount" label="任务" width="90" />
            <el-table-column label="最近更新" min-width="160">
              <template #default="{ row }">{{ formatDate(row.updatedAt) }}</template>
            </el-table-column>
          </el-table>
        </div>
      </template>
    </section>

    <el-dialog
      v-model="temporaryPasswordVisible"
      class="temporary-password-dialog"
      title="一次性临时密码"
      width="min(480px, calc(100vw - 32px))"
      :close-on-click-modal="false"
      @close="clearTemporaryPassword"
    >
      <p class="temporary-password-copy">
        {{ resetUsername }} 的临时密码仅显示这一次。请通过安全方式交给用户，并提醒其首次登录后立即修改。
      </p>
      <code class="temporary-password-value">{{ temporaryPassword }}</code>
      <p v-if="copyFeedback" class="temporary-password-feedback" aria-live="polite">
        {{ copyFeedback }}
      </p>
      <template #footer>
        <el-button @click="temporaryPasswordVisible = false">关闭</el-button>
        <el-button type="primary" @click="copyTemporaryPassword">复制密码</el-button>
      </template>
    </el-dialog>
  </section>
</template>
