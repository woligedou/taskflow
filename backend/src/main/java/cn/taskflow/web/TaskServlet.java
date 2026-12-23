package cn.taskflow.web;

import cn.taskflow.model.PublicUser;
import cn.taskflow.model.ChecklistModels.ListResult;
import cn.taskflow.model.CommentModels.Comment;
import cn.taskflow.model.CommentModels.Page;
import cn.taskflow.model.TaskModels.DeleteResult;
import cn.taskflow.model.TaskModels.Summary;
import cn.taskflow.security.AuthenticationFilter;
import cn.taskflow.service.BoardService;
import cn.taskflow.service.ChecklistService;
import cn.taskflow.service.CommentService;
import cn.taskflow.service.TaskFailure;
import cn.taskflow.service.TaskService;
import cn.taskflow.websocket.ProjectEventHub;
import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;

@WebServlet("/api/tasks/*")
public final class TaskServlet extends HttpServlet {
    private final TaskService taskService = new TaskService();
    private final BoardService boardService = new BoardService();
    private final ChecklistService checklistService = new ChecklistService();
    private final CommentService commentService = new CommentService();

    @Override
    protected void doGet(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long userId = currentUserId(request, response);
        if (userId == null) return;
        try {
            String pathInfo = request.getPathInfo();
            if (pathInfo != null && pathInfo.matches("/[0-9]+/checklist")) {
                long taskId = taskId(pathInfo.substring(0, pathInfo.length() - "/checklist".length()));
                ListResult checklist = checklistService.list(userId, taskId);
                ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(checklist));
                return;
            }
            if (pathInfo != null && pathInfo.matches("/[0-9]+/comments")) {
                long taskId = taskId(pathInfo.substring(0, pathInfo.length() - "/comments".length()));
                Page comments = commentService.list(userId, taskId, page(request), size(request));
                ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(comments));
                return;
            }
            long taskId = taskId(request.getPathInfo());
            Summary task = taskService.getTask(userId, taskId);
            ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(task));
        } catch (TaskFailure failure) {
            writeFailure(response, failure);
        }
    }

    @Override
    protected void doPost(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long userId = currentUserId(request, response);
        if (userId == null) return;
        try {
            String pathInfo = request.getPathInfo();
            if (pathInfo != null && pathInfo.matches("/[0-9]+/comments")) {
                long taskId = taskId(pathInfo.substring(0, pathInfo.length() - "/comments".length()));
                CommentCreateRequest body = JsonRequestReader.read(request, CommentCreateRequest.class);
                if (body == null) throw TaskFailure.invalidRequest();
                Comment created = commentService.create(userId, taskId, body.content());
                ApiResponseWriter.write(response, HttpServletResponse.SC_CREATED, ApiResponse.success(created));
                return;
            }
            if (pathInfo == null || !pathInfo.matches("/[0-9]+/checklist")) {
                throw TaskFailure.invalidRequest();
            }
            long taskId = taskId(pathInfo.substring(0, pathInfo.length() - "/checklist".length()));
            ChecklistCreateRequest body = JsonRequestReader.read(request, ChecklistCreateRequest.class);
            if (body == null) throw TaskFailure.invalidRequest();
            ApiResponseWriter.write(
                    response,
                    HttpServletResponse.SC_CREATED,
                    ApiResponse.success(checklistService.create(userId, taskId, body.content(), body.version()))
            );
        } catch (JsonRequestReader.InvalidJsonRequestException exception) {
            writeFailure(response, TaskFailure.invalidRequest());
        } catch (TaskFailure failure) {
            writeFailure(response, failure);
        }
    }

    @Override
    protected void doPut(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long userId = currentUserId(request, response);
        if (userId == null) return;

        String pathInfo = request.getPathInfo();
        if (pathInfo != null && pathInfo.matches("/[0-9]+/status")) {
            try {
                long taskId = taskId(pathInfo.substring(0, pathInfo.length() - "/status".length()));
                StatusUpdateRequest body = JsonRequestReader.read(request, StatusUpdateRequest.class);
                if (body == null) throw TaskFailure.invalidRequest();
                Summary task = boardService.updateStatus(
                        userId,
                        taskId,
                        body.status(),
                        body.sortOrder(),
                        body.version()
                );
                ProjectEventHub.publishTaskMoved(task.projectId(), userId, task);
                ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(task));
            } catch (JsonRequestReader.InvalidJsonRequestException exception) {
                writeFailure(response, TaskFailure.invalidRequest());
            } catch (TaskFailure failure) {
                writeFailure(response, failure);
            }
            return;
        }

        if (pathInfo != null && pathInfo.matches("/[0-9]+/assignees")) {
            try {
                long taskId = taskId(pathInfo.substring(0, pathInfo.length() - "/assignees".length()));
                TaskService.AssigneeRequest body = JsonRequestReader.read(request, TaskService.AssigneeRequest.class);
                if (body == null) throw TaskFailure.invalidRequest();
                Summary task = taskService.updateAssignees(userId, taskId, body);
                ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(task));
            } catch (JsonRequestReader.InvalidJsonRequestException exception) {
                writeFailure(response, TaskFailure.invalidRequest());
            } catch (TaskFailure failure) {
                writeFailure(response, failure);
            }
            return;
        }

        try {
            long taskId = taskId(pathInfo);
            TaskService.UpdateRequest body = JsonRequestReader.read(request, TaskService.UpdateRequest.class);
            if (body == null) throw TaskFailure.invalidRequest();
            Summary task = taskService.updateTask(userId, taskId, body);
            ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(task));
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
            long taskId = taskId(request.getPathInfo());
            DeleteRequest body = JsonRequestReader.read(request, DeleteRequest.class);
            if (body == null) throw TaskFailure.invalidRequest();
            DeleteResult deleted = taskService.deleteTask(userId, taskId, body.version());
            ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(deleted));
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

    private long taskId(String pathInfo) throws TaskFailure {
        if (pathInfo == null || !pathInfo.matches("/[0-9]+")) throw TaskFailure.invalidRequest();
        try {
            long id = Long.parseLong(pathInfo.substring(1));
            if (id <= 0) throw TaskFailure.invalidRequest();
            return id;
        } catch (NumberFormatException exception) {
            throw TaskFailure.invalidRequest();
        }
    }

    private int page(HttpServletRequest request) throws TaskFailure {
        return queryInt(request.getParameter("page"), 1);
    }

    private int size(HttpServletRequest request) throws TaskFailure {
        return queryInt(request.getParameter("size"), 20);
    }

    private int queryInt(String value, int defaultValue) throws TaskFailure {
        if (value == null || value.isBlank()) return defaultValue;
        try {
            int parsed = Integer.parseInt(value);
            if (parsed <= 0) throw TaskFailure.invalidRequest();
            return parsed;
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

    public record DeleteRequest(Long version) {
    }

    public record StatusUpdateRequest(String status, Long sortOrder, Long version) {
    }

    public record ChecklistCreateRequest(String content, Long version) {
    }

    public record CommentCreateRequest(String content) {
    }
}
