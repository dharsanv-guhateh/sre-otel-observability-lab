# Spring PetClinic + OpenTelemetry Java agent.
# Built once on each laptop by `./lab.sh up` (a few minutes the first time, cached after that).

# ---- build: compile PetClinic from source ----
FROM eclipse-temurin:21-jdk AS build
ARG PETCLINIC_REF=main
RUN apt-get update \
 && apt-get install -y --no-install-recommends git \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
RUN git clone --depth 1 --branch "${PETCLINIC_REF}" https://github.com/spring-projects/spring-petclinic.git .
RUN --mount=type=cache,target=/root/.m2 \
    ./mvnw -q -DskipTests package \
 && cp target/spring-petclinic-*.jar /app.jar

# ---- run: small JRE image, the app and the agent ----
FROM eclipse-temurin:21-jre
ARG OTEL_JAVA_AGENT_VERSION=2.34.0
# 755, not 644: the mode also applies to the /otel folder ADD creates, which needs the x bit.
ADD --chmod=755 https://github.com/open-telemetry/opentelemetry-java-instrumentation/releases/download/v${OTEL_JAVA_AGENT_VERSION}/opentelemetry-javaagent.jar /otel/opentelemetry-javaagent.jar
COPY --from=build /app.jar /app/app.jar
RUN useradd --system --uid 10001 --no-create-home petclinic
USER petclinic
ENV JAVA_OPTS="-Xms128m -Xmx256m -XX:+UseSerialGC"
EXPOSE 8080
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -javaagent:/otel/opentelemetry-javaagent.jar -jar /app/app.jar"]
