package cn.taskflow.web;

import cn.taskflow.model.ChecklistModels.DeleteResult;
import cn.taskflow.model.ChecklistModels.MutationResult;
import cn.taskflow.model.PublicUser;
import cn.taskflow.security.AuthenticationFilter;
import cn.taskflow.service.ChecklistService;
import cn.taskflow.service.TaskFailure;
import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;

@WebServlet("/api/checklist/*")
public final class ChecklistServlet extends HttpServlet {
    private final ChecklistService checklistService = new ChecklistService();

    @Override
    protected void doPut(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long userId = currentUserId(request, response);
        if (userId == null) return;
        try {
            long itemId = itemId(request.getPathInfo());
            UpdateRequest body = JsonRequestReader.read(request, UpdateRequest.class);
            if (body == null) throw TaskFailure.invalidRequest();
            MutationResult result = checklistService.update(
                    userId,
                    itemId,
                    body.content(),
                    body.isDone(),
                    body.sortOrder(),
                    body.version()
            );
            ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(result));
        } catch (JsonRequestReader.InvalidJsonRequestException exception) {
            writeFailure(response, TaskFailure.invalidRequest());
        } catch (TaskFailure failure) {
            writeFailure(response, failure);
        }
    }

    @Override
    protected void doDelete(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long userId = currentUserId(request, response);
        if (userId == null) return;
        try {
            long itemId = itemId(request.getPathInfo());
            DeleteRequest body = JsonRequestReader.read(request, DeleteRequest.class);
            if (body == null) throw TaskFailure.invalidRequest();
            DeleteResult result = checklistService.delete(userId, itemId, body.version());
            ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(result));
        } catch (JsonRequestReader.InvalidJsonRequestException exception) {
            writeFailure(response, TaskFailure.invalidRequest());
        } catch (TaskFailure failure) {
            writeFailure(response, failure);
        }
    }

    private Long currentUserId(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Object currentUser = request.getAttribute(AuthenticationFilter.CURRENT_USER_ATTRIBUTE);
        if (currentUser instanceof PublicUser user) return user.id();
        ApiResponseWriter.write(
                response,
                HttpServletResponse.SC_UNAUTHORIZED,
                ApiResponse.failure("UNAUTHENTICATED", "A valid session is required.", null)
        );
        return null;
    }

    private long itemId(String pathInfo) throws TaskFailure {
        if (pathInfo == null || !pathInfo.matches("/[0-9]+")) throw TaskFailure.invalidRequest();
        try {
            long id = Long.parseLong(pathInfo.substring(1));
            if (id <= 0) throw TaskFailure.invalidRequest();
            return id;
        } catch (NumberFormatException exception) {
            throw TaskFailure.invalidRequest();
        }
    }

    private void writeFailure(HttpServletResponse response, TaskFailure failure) throws IOException {
        ApiResponseWriter.write(
                response,
                failure.status(),
                ApiResponse.failure(failure.code(), failure.publicMessage(), failure.data())
        );
    }

    public record UpdateRequest(String content, Boolean isDone, Long sortOrder, Long version) {
    }

    public record DeleteRequest(Long version) {
    }
}
