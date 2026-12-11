package com.sre.auth;

import io.opentelemetry.api.GlobalOpenTelemetry;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.StatusCode;
import io.opentelemetry.api.trace.Tracer;
import jakarta.servlet.http.HttpServletResponse;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Controller;
import org.springframework.ui.Model;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.client.RestTemplate;

@Controller
public class LoginController {

    private static final Logger logger = LoggerFactory.getLogger(LoginController.class);
    private final RestTemplate restTemplate;
    private final Tracer tracer = GlobalOpenTelemetry.getTracer("com.sre.auth.LoginController");

    public LoginController(RestTemplate restTemplate) {
        this.restTemplate = restTemplate;
    }

    @GetMapping({"/", "/login"})
    public String showLoginPage() {
        return "login";
    }

    @PostMapping("/login")
    public String handleLogin(
            @RequestParam String username,
            @RequestParam String password,
            Model model,
            HttpServletResponse response) {

        Span currentSpan = Span.current();
        currentSpan.setAttribute("auth.username", username);
        logger.info("Authentication attempt initiated for user={}", username);

        Span verifySpan = tracer.spanBuilder("verify-credentials").startSpan();
        try {
            Thread.sleep(150);

            if ("admin@guhatec.org".equalsIgnoreCase(username.trim()) && "admin123".equals(password)) {
                verifySpan.setAttribute("auth.status", "SUCCESS");
                logger.info("Login succeeded for user={}. Fetching catalog from OTel Demo...", username);

                String otelDemoUrl = System.getenv().getOrDefault(
                        "OTEL_DEMO_URL", "http://localhost:8080/api/products/OLJCESPC7Z");
                try {
                    String productResponse = restTemplate.getForObject(otelDemoUrl, String.class);
                    model.addAttribute("success", "Login successful! Connected to OTel Demo backend.");
                    model.addAttribute("demoData", productResponse != null && productResponse.length() > 120
                            ? productResponse.substring(0, 120) + "..." : productResponse);
                } catch (Exception downstreamEx) {
                    logger.warn("Login succeeded, but OTel Demo backend was unreachable: {}", downstreamEx.getMessage());
                    model.addAttribute("success", "Login successful! (Start OTel Demo on :8080 to see downstream traces)");
                }
                return "login";
            } else {
                throw new SecurityException("Invalid email/username or password");
            }
        } catch (Exception e) {
            logger.error("Authentication failed for user={}: {}", username, e.getMessage());
            currentSpan.recordException(e);
            currentSpan.setStatus(StatusCode.ERROR, e.getMessage());
            verifySpan.setStatus(StatusCode.ERROR, e.getMessage());
            // Return 401 so HTTP metrics (http_server_request_duration_seconds_count)
            // record the failure. With 200, dashboards and alerts would never see it.
            response.setStatus(HttpServletResponse.SC_UNAUTHORIZED);
            model.addAttribute("error", "Invalid credentials. Try admin@guhatec.org / admin123");
            return "login";
        } finally {
            verifySpan.end();
        }
    }
}
