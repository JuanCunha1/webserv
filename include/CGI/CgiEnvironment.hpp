#pragma once

#include <string>
#include <vector>

#include "config/LocationConfig.hpp"
#include "config/ServerConfig.hpp"
#include "protocol/Request.hpp"

class CgiEnvironment
{
public:
	static bool isCgiRequest(
		const Request &request,
		const LocationConfig &location,
		std::string &extension);

	static bool findInterpreter(
		const LocationConfig &location,
		const std::string &extension,
		std::string &interpreter);

	static bool resolveScriptPath(
		const Request &request,
		const ServerConfig &server,
		const LocationConfig &location,
		std::string &scriptPath);

	static std::vector<std::string> build(
		const Request &request,
		const std::string &scriptPath,
		const ServerConfig &server,
		const LocationConfig &location,
		int clientFd);

private:
	static std::string uriPath(const std::string &target);
	static std::string queryString(const std::string &target);
	static std::string upperHeaderName(const std::string &name);
};
