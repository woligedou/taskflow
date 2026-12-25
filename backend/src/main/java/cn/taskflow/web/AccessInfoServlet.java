package cn.taskflow.web;

import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;
import java.util.List;

/**
 * Returns the PC's current LAN / hotspot IPv4 origins for the phone scan-to-connect QR code.
 */
@WebServlet("/api/access-info")
public final class AccessInfoServlet extends HttpServlet {
    @Override
    protected void doGet(HttpServletRequest request, HttpServletResponse response) throws IOException {
        int port = request.getLocalPort() > 0 ? request.getLocalPort() : request.getServerPort();
        List<LanAddressResolver.Candidate> discovered = LanAddressResolver.discover(port);
        String primaryUrl = discovered.isEmpty() ? null : discovered.get(0).url();
        List<CandidateItem> items = discovered.stream()
                .map(c -> new CandidateItem(c.ip(), c.url(), c.label(), c.interfaceName()))
                .toList();
        ApiResponseWriter.write(
                response,
                HttpServletResponse.SC_OK,
                ApiResponse.success(new AccessInfoData(primaryUrl, port, items, System.currentTimeMillis()))
        );
    }

    private record AccessInfoData(String url, int port, List<CandidateItem> candidates, long serverTime) {
    }

    private record CandidateItem(String ip, String url, String label, String interfaceName) {
    }
}
