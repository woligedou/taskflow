package cn.taskflow.web;

import cn.taskflow.model.AiModels.AskRequest;
import cn.taskflow.model.AiModels.AskResult;
import cn.taskflow.model.PublicUser;
import cn.taskflow.security.AuthenticationFilter;
import cn.taskflow.service.AiFailure;
import cn.taskflow.service.AiService;
import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;

@WebServlet("/api/ai/ask")
public final class AiServlet extends HttpServlet {
    private final AiService aiService = new AiService();

    @Override
    protected void doPost(HttpServletRequest request, HttpServletResponse response) throws IOException {
        if (!(request.getAttribute(AuthenticationFilter.CURRENT_USER_ATTRIBUTE) instanceof PublicUser)) {
            writeFailure(response, new AiFailure(
                    HttpServletResponse.SC_UNAUTHORIZED,
                    "UNAUTHENTICATED",
                    "A valid session is required."
            ));
            return;
        }
        try {
            AskRequest body = JsonRequestReader.read(request, AskRequest.class);
            if (body == null) throw AiFailure.invalidRequest();
            AskResult result = aiService.ask(body.question());
            ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(result));
        } catch (JsonRequestReader.InvalidJsonRequestException exception) {
            writeFailure(response, AiFailure.invalidRequest());
        } catch (AiFailure failure) {
            writeFailure(response, failure);
        }
    }

    private void writeFailure(HttpServletResponse response, AiFailure failure) throws IOException {
        ApiResponseWriter.write(
                response,
                failure.status(),
                ApiResponse.failure(failure.code(), failure.publicMessage(), null)
        );
    }
}
