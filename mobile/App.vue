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
  color: #20282d;
  background: #f4f6f7;
  font-family: "Microsoft YaHei", sans-serif;
}
</style>
