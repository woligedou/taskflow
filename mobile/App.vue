<script>
import { pauseProjectRealtime, resumeProjectRealtime } from "./common/realtime.js";

export default {
  onLaunch() {
    console.info("TaskFlow mobile launched");
  },
  onShow() {
    resumeProjectRealtime();
  },
  onHide() {
    pauseProjectRealtime();
  },
};
</script>

<style lang="scss">
page {
  min-height: 100%;
  color: #1d1d1f;
  background: #F6F7F9;
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", "PingFang SC", "Noto Sans SC", "Microsoft YaHei", sans-serif;
  -webkit-font-smoothing: antialiased;
}
</style>
