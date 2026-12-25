package cn.taskflow.web;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.net.SocketException;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.Enumeration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * Discovers private IPv4 origins on this PC that a phone on the same Wi-Fi or PC hotspot can use.
 * Loopback (127.*), link-local (169.254.*), public IPs and virtual adapters (VMware/VirtualBox/WSL/etc.)
 * are excluded; the Windows Mobile Hotspot adapter (192.168.137.x) is kept as a candidate.
 */
public final class LanAddressResolver {
    private static final List<String> VIRTUAL_ADAPTER_KEYWORDS = List.of(
            "vmware", "vmnet", "virtualbox", "vbox", "vethernet", "hyper-v", "wsl", "docker",
            "bluetooth", "蓝牙", "tailscale", "zerotier", "npcap", "teredo", "isatap", "loopback"
    );

    private LanAddressResolver() {
    }

    public record Candidate(String ip, String url, String label, String interfaceName, int rank) {
    }

    public static List<Candidate> discover(int port) {
        List<Candidate> found = new ArrayList<>();
        try {
            Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
            if (interfaces == null) return List.of();
            while (interfaces.hasMoreElements()) {
                NetworkInterface nic = interfaces.nextElement();
                try {
                    if (!nic.isUp() || nic.isLoopback() || nic.isPointToPoint()) continue;
                } catch (SocketException ignored) {
                    continue;
                }
                String name = String.valueOf(nic.getName());
                String display = String.valueOf(nic.getDisplayName());
                String combined = (name + " " + display).toLowerCase(Locale.ROOT);
                if (isVirtualAdapter(combined)) continue;

                Enumeration<InetAddress> addresses = nic.getInetAddresses();
                while (addresses.hasMoreElements()) {
                    InetAddress address = addresses.nextElement();
                    if (!(address instanceof Inet4Address)) continue;
                    String ip = address.getHostAddress();
                    if (!isPrivateIpv4(ip)) continue;
                    found.add(new Candidate(ip, buildUrl(ip, port), labelFor(ip, combined), name, rankFor(ip, combined)));
                }
            }
        } catch (SocketException ignored) {
            return List.of();
        }

        Map<String, Candidate> uniqueByIp = new LinkedHashMap<>();
        found.stream()
                .sorted(Comparator.comparingInt(Candidate::rank).thenComparing(Candidate::ip))
                .forEach(candidate -> uniqueByIp.putIfAbsent(candidate.ip(), candidate));
        return List.copyOf(uniqueByIp.values());
    }

    static boolean isVirtualAdapter(String combinedLower) {
        for (String keyword : VIRTUAL_ADAPTER_KEYWORDS) {
            if (combinedLower.contains(keyword)) return true;
        }
        return false;
    }

    static boolean isPrivateIpv4(String ip) {
        if (ip == null) return false;
        String[] parts = ip.split("\\.", -1);
        if (parts.length != 4) return false;
        int[] octets = new int[4];
        for (int i = 0; i < 4; i++) {
            String part = parts[i];
            if (part.isEmpty() || part.length() > 3) return false;
            if (part.length() > 1 && part.charAt(0) == '0') return false;
            for (int c = 0; c < part.length(); c++) {
                char ch = part.charAt(c);
                if (ch < '0' || ch > '9') return false;
            }
            octets[i] = Integer.parseInt(part);
            if (octets[i] > 255) return false;
        }
        return octets[0] == 10
                || (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31)
                || (octets[0] == 192 && octets[1] == 168);
    }

    private static int rankFor(String ip, String combined) {
        if (ip.startsWith("192.168.137.") || combined.contains("wi-fi direct")) return 30;
        if (isWifiLabel(combined)) return 10;
        if (combined.contains("ethernet") || combined.contains("以太网")) return 20;
        return 40;
    }

    private static String labelFor(String ip, String combined) {
        if (ip.startsWith("192.168.137.") || combined.contains("wi-fi direct")) return "移动热点";
        if (isWifiLabel(combined)) return "Wi-Fi";
        if (combined.contains("ethernet") || combined.contains("以太网")) return "有线网络";
        return "局域网";
    }

    private static boolean isWifiLabel(String combined) {
        return combined.contains("wlan") || combined.contains("wi-fi") || combined.contains("wifi")
                || combined.contains("wireless") || combined.contains("无线");
    }

    private static String buildUrl(String ip, int port) {
        if (port == 80) return "http://" + ip;
        return "http://" + ip + ":" + port;
    }
}
