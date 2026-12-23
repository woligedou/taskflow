package cn.taskflow.web;

import cn.taskflow.model.PublicUser;
import cn.taskflow.security.AuthenticationFilter;
import cn.taskflow.model.ProjectModels.Member;
import cn.taskflow.model.ProjectModels.MembershipChange;
import cn.taskflow.model.ProjectModels.UserSummary;
import cn.taskflow.model.TaskModels.Page;
import cn.taskflow.model.TaskModels.Summary;
import cn.taskflow.model.TaskModels.Board;
import cn.taskflow.service.BoardService;
import cn.taskflow.service.ProjectFailure;
import cn.taskflow.service.ProjectService;
import cn.taskflow.service.TaskFailure;
import cn.taskflow.service.TaskService;
import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;
import java.util.List;

@WebServlet("/api/projects/*")
public final class ProjectServlet extends HttpServlet {
    private final ProjectService projectService = new ProjectService();
    private final TaskService taskService = new TaskService();
    private final BoardService boardService = new BoardService();

    @Override
    protected void doGet(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long userId = currentUserId(request, response);
        if (userId == null) return;

        String pathInfo = request.getPathInfo();
        try {
            if (pathInfo == null || "/".equals(pathInfo)) {
                int page = integerParameter(request, "page", 1);
                int size = integerParameter(request, "size", 20);
                ApiResponseWriter.write(
                        response,
                        HttpServletResponse.SC_OK,
                        ApiResponse.success(projectService.listProjects(
                                userId,
                                request.getParameter("status"),
                                page,
                                size
                        ))
                );
                return;
            }

            if (pathInfo.matches("/[0-9]+/members/search")) {
                long projectId = projectId(pathInfo.substring(0, pathInfo.length() - "/members/search".length()));
                List<UserSummary> users = projectService.searchMembers(
                        userId,
                        projectId,
                        request.getParameter("q")
                );
                ApiResponseWriter.write(
                        response,
                        HttpServletResponse.SC_OK,
                        ApiResponse.success(new UserSearchData(users))
                );
                return;
            }

            if (pathInfo.matches("/[0-9]+/tasks")) {
                try {
                    long projectId = projectId(pathInfo.substring(0, pathInfo.length() - "/tasks".length()));
                    int page = taskIntegerParameter(request, "page", 1);
                    int size = taskIntegerParameter(request, "size", 20);
                    Page tasks = taskService.listProjectTasks(userId, projectId, page, size);
                    ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(tasks));
                } catch (TaskFailure failure) {
                    writeTaskFailure(response, failure);
                }
                return;
            }

            if (pathInfo.matches("/[0-9]+/board")) {
                try {
                    long projectId = projectId(pathInfo.substring(0, pathInfo.length() - "/board".length()));
                    Board board = boardService.getBoard(
                            userId,
                            projectId,
                            request.getParameter("assigneeId"),
                            request.getParameter("labelIds"),
                            request.getParameter("priority")
                    );
                    ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(board));
                } catch (TaskFailure failure) {
                    writeTaskFailure(response, failure);
                }
                return;
            }

            long projectId = projectId(pathInfo);
            ApiResponseWriter.write(
                    response,
                    HttpServletResponse.SC_OK,
                    ApiResponse.success(projectService.getProject(userId, projectId))
            );
        } catch (ProjectFailure failure) {
            writeFailure(response, failure);
        }
    }

    @Override
    protected void doPost(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long userId = currentUserId(request, response);
        if (userId == null) return;

        String pathInfo = request.getPathInfo();
        if (pathInfo == null || "/".equals(pathInfo)) {
            try {
                ProjectService.CreateRequest body = JsonRequestReader.read(
                        request,
                        ProjectService.CreateRequest.class
                );
                ApiResponseWriter.write(
                        response,
                        HttpServletResponse.SC_CREATED,
                        ApiResponse.success(projectService.createProject(userId, body))
                );
            } catch (JsonRequestReader.InvalidJsonRequestException exception) {
                writeFailure(response, ProjectFailure.invalidRequest());
            } catch (ProjectFailure failure) {
                writeFailure(response, failure);
            }
            return;
        }

        if (pathInfo.matches("/[0-9]+/tasks")) {
            try {
                long projectId = projectId(pathInfo.substring(0, pathInfo.length() - "/tasks".length()));
                TaskService.CreateRequest body = JsonRequestReader.read(request, TaskService.CreateRequest.class);
                if (body == null) throw TaskFailure.invalidRequest();
                Summary task = taskService.createTask(userId, projectId, body);
                ApiResponseWriter.write(
                        response,
                        HttpServletResponse.SC_CREATED,
                        ApiResponse.success(task)
                );
            } catch (JsonRequestReader.InvalidJsonRequestException exception) {
                writeTaskFailure(response, TaskFailure.invalidRequest());
            } catch (TaskFailure failure) {
                writeTaskFailure(response, failure);
            } catch (ProjectFailure failure) {
                writeTaskFailure(response, TaskFailure.invalidRequest());
            }
            return;
        }

        if (pathInfo.matches("/[0-9]+/members")) {
            try {
                long projectId = projectId(pathInfo.substring(0, pathInfo.length() - "/members".length()));
                AddMemberRequest body = JsonRequestReader.read(request, AddMemberRequest.class);
                Member member = projectService.addMember(
                        userId,
                        projectId,
                        body == null ? null : body.username()
                );
                ApiResponseWriter.write(
                        response,
                        HttpServletResponse.SC_CREATED,
                        ApiResponse.success(member)
                );
            } catch (JsonRequestReader.InvalidJsonRequestException exception) {
                writeFailure(response, ProjectFailure.invalidRequest());
            } catch (ProjectFailure failure) {
                writeFailure(response, failure);
            }
            return;
        }

        if (pathInfo.matches("/[0-9]+/leave")) {
            try {
                long projectId = projectId(pathInfo.substring(0, pathInfo.length() - "/leave".length()));
                MembershipChange change = projectService.leaveProject(userId, projectId);
                ApiResponseWriter.write(
                        response,
                        HttpServletResponse.SC_OK,
                        ApiResponse.success(change)
                );
            } catch (ProjectFailure failure) {
                writeFailure(response, failure);
            }
            return;
        }

        if (pathInfo.matches("/[0-9]+/transfer")) {
            try {
                long projectId = projectId(pathInfo.substring(0, pathInfo.length() - "/transfer".length()));
                TransferOwnerRequest body = JsonRequestReader.read(request, TransferOwnerRequest.class);
                if (body == null || body.userId() == null) throw ProjectFailure.invalidRequest();
                ApiResponseWriter.write(
                        response,
                        HttpServletResponse.SC_OK,
                        ApiResponse.success(projectService.transferOwnership(userId, projectId, body.userId()))
                );
            } catch (JsonRequestReader.InvalidJsonRequestException exception) {
                writeFailure(response, ProjectFailure.invalidRequest());
            } catch (ProjectFailure failure) {
                writeFailure(response, failure);
            }
            return;
        }

        if (!pathInfo.matches("/[0-9]+/archive")) {
            writeFailure(response, ProjectFailure.notFound());
            return;
        }

        try {
            long projectId = projectId(pathInfo.substring(0, pathInfo.length() - "/archive".length()));
            ArchiveRequest body = JsonRequestReader.read(request, ArchiveRequest.class);
            ApiResponseWriter.write(
                    response,
                    HttpServletResponse.SC_OK,
                    ApiResponse.success(projectService.setProjectStatus(
                            userId,
                            projectId,
                            body == null ? null : body.status()
                    ))
            );
        } catch (JsonRequestReader.InvalidJsonRequestException exception) {
            writeFailure(response, ProjectFailure.invalidRequest());
        } catch (ProjectFailure failure) {
            writeFailure(response, failure);
        }
    }

    @Override
    protected void doPut(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long userId = currentUserId(request, response);
        if (userId == null) return;
        try {
            long projectId = projectId(request.getPathInfo());
            ProjectService.CreateRequest body = JsonRequestReader.read(
                    request,
                    ProjectService.CreateRequest.class
            );
            ApiResponseWriter.write(
                    response,
                    HttpServletResponse.SC_OK,
                    ApiResponse.success(projectService.updateProject(userId, projectId, body))
            );
        } catch (JsonRequestReader.InvalidJsonRequestException exception) {
            writeFailure(response, ProjectFailure.invalidRequest());
        } catch (ProjectFailure failure) {
            writeFailure(response, failure);
        }
    }

    @Override
    protected void doDelete(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long userId = currentUserId(request, response);
        if (userId == null) return;
        String pathInfo = request.getPathInfo();
        if (pathInfo != null && pathInfo.matches("/[0-9]+/members/[0-9]+")) {
            try {
                int membersSegment = pathInfo.indexOf("/members/");
                long projectId = projectId(pathInfo.substring(0, membersSegment));
                long targetUserId = positiveId(pathInfo.substring(membersSegment + "/members/".length()));
                MembershipChange change = projectService.removeMember(userId, projectId, targetUserId);
                ApiResponseWriter.write(
                        response,
                        HttpServletResponse.SC_OK,
                        ApiResponse.success(change)
                );
            } catch (ProjectFailure failure) {
                writeFailure(response, failure);
            }
            return;
        }

        try {
            long projectId = projectId(pathInfo);
            DeleteRequest body = JsonRequestReader.read(request, DeleteRequest.class);
            if (body == null) throw ProjectFailure.invalidRequest();
            projectService.deleteProject(userId, projectId, body.confirmationName());
            ApiResponseWriter.write(
                    response,
                    HttpServletResponse.SC_OK,
                    ApiResponse.success(null)
            );
        } catch (JsonRequestReader.InvalidJsonRequestException exception) {
            writeFailure(response, ProjectFailure.invalidRequest());
        } catch (ProjectFailure failure) {
            writeFailure(response, failure);
        }
    }

    private Long currentUserId(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Object currentUser = request.getAttribute(AuthenticationFilter.CURRENT_USER_ATTRIBUTE);
        if (currentUser instanceof PublicUser user) return user.id();
        writeFailure(response, new ProjectFailure(
                HttpServletResponse.SC_UNAUTHORIZED,
                "UNAUTHENTICATED",
                "A valid session is required."
        ));
        return null;
    }

    private int integerParameter(HttpServletRequest request, String name, int defaultValue)
            throws ProjectFailure {
        String value = request.getParameter(name);
        if (value == null || value.isBlank()) return defaultValue;
        try {
            return Integer.parseInt(value);
        } catch (NumberFormatException exception) {
            throw ProjectFailure.invalidRequest();
        }
    }

    private int taskIntegerParameter(HttpServletRequest request, String name, int defaultValue)
            throws TaskFailure {
        String value = request.getParameter(name);
        if (value == null || value.isBlank()) return defaultValue;
        try {
            return Integer.parseInt(value);
        } catch (NumberFormatException exception) {
            throw TaskFailure.invalidRequest();
        }
    }

    private long projectId(String pathInfo) throws ProjectFailure {
        if (pathInfo == null || !pathInfo.matches("/[0-9]+")) throw ProjectFailure.invalidRequest();
        try {
            long id = Long.parseLong(pathInfo.substring(1));
            if (id <= 0) throw ProjectFailure.invalidRequest();
            return id;
        } catch (NumberFormatException exception) {
            throw ProjectFailure.invalidRequest();
        }
    }

    private long positiveId(String value) throws ProjectFailure {
        try {
            long id = Long.parseLong(value);
            if (id <= 0) throw ProjectFailure.invalidRequest();
            return id;
        } catch (NumberFormatException exception) {
            throw ProjectFailure.invalidRequest();
        }
    }

    private void writeFailure(HttpServletResponse response, ProjectFailure failure) throws IOException {
        ApiResponseWriter.write(
                response,
                failure.status(),
                ApiResponse.failure(failure.code(), failure.publicMessage(), null)
        );
    }

    private void writeTaskFailure(HttpServletResponse response, TaskFailure failure) throws IOException {
        ApiResponseWriter.write(
                response,
                failure.status(),
                ApiResponse.failure(failure.code(), failure.publicMessage(), failure.data())
        );
    }

    public record ArchiveRequest(String status) {
    }

    public record DeleteRequest(String confirmationName) {
    }

    public record AddMemberRequest(String username) {
    }

    public record TransferOwnerRequest(Long userId) {
    }

    public record UserSearchData(List<UserSummary> items) {
    }
}
