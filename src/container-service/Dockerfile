# Build context is this directory: az acr build ... src/container-service
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
WORKDIR /src
COPY ContainerService.csproj ./
RUN dotnet restore
COPY . .
RUN dotnet publish -c Release --no-restore -o /app

FROM mcr.microsoft.com/dotnet/aspnet:10.0
WORKDIR /app
COPY --from=build /app ./
# Plain HTTP on 8080; TLS to the pod is the Istio sidecar's job.
USER $APP_UID
EXPOSE 8080
ENTRYPOINT ["dotnet", "ContainerService.dll"]
