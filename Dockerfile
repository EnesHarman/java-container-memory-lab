FROM eclipse-temurin:21-jdk
WORKDIR /app
COPY src/App.java .
RUN javac App.java && rm App.java
# No ENTRYPOINT on purpose: each script passes the full "java <flags> App <scenario>" command,
# so the JVM flags are visible in the article. java is then PID 1 (handy for "jcmd 1").
CMD ["java", "App", "flags"]
