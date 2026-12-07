#include "CGI/CgiEnvironment.hpp"

#include "protocol/handlers/HandlerUtils.hpp"

#include <algorithm>
#include <cctype>
#include <sstream>
#include <map>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <sys/stat.h>
#include <unistd.h>
#include <iostream>

std::string CgiEnvironment::uriPath(const std::string &target)
{
	size_t query = target.find('?');
	if (query == std::string::npos)
		return target;
	return target.substr(0, query);
}

std::string CgiEnvironment::queryString(const std::string &target)
{
	size_t query = target.find('?');
	if (query == std::string::npos || query + 1 >= target.size())
		return "";
	return target.substr(query + 1);
}

std::string CgiEnvironment::upperHeaderName(const std::string &name)
{
	std::string result;
	result.reserve(name.size());
	for (size_t i = 0; i < name.size(); ++i)
	{
		unsigned char c = static_cast<unsigned char>(name[i]);
		if (c == '-')
			result += '_';
		else
			result += static_cast<char>(std::toupper(c));
	}
	return result;
}

bool CgiEnvironment::isCgiRequest(
	const Request &request,
	const LocationConfig &location,
	std::string &extension)
{
	extension.clear();
	std::string path = uriPath(request.getTarget());
	size_t slash = path.find_last_of('/');
	size_t dot = path.find_last_of('.');

	if (dot == std::string::npos || (slash != std::string::npos && dot < slash))
		return false;

	extension = path.substr(dot);
	for (size_t i = 0; i < extension.size(); ++i)
		extension[i] = static_cast<char>(std::tolower(
			static_cast<unsigned char>(extension[i])));
	return location.cgiInterpreters.find(extension) !=
		location.cgiInterpreters.end();
}

bool CgiEnvironment::findInterpreter(
	const LocationConfig &location,
	const std::string &extension,
	std::string &interpreter)
{
	std::string normalized = extension;
	for (size_t i = 0; i < normalized.size(); ++i)
		normalized[i] = static_cast<char>(std::tolower(
			static_cast<unsigned char>(normalized[i])));

	std::map<std::string, std::string>::const_iterator it =
		location.cgiInterpreters.find(normalized);
	if (it == location.cgiInterpreters.end())
	{
		interpreter.clear();
		return false;
	}
	interpreter = it->second;
	return !interpreter.empty();
}

bool CgiEnvironment::resolveScriptPath(
    const Request &request,
    const ServerConfig &server,
    const LocationConfig &location,
    std::string &scriptPath)
{
    std::string uri = uriPath(request.getTarget());

    if (uri.empty() || uri[0] != '/' ||
        HandlerUtils::hasUnsafeSegment(uri))
        return false;

    const LocationConfig *resourceLocation = NULL;
    size_t bestLength = 0;

    // Find the longest matching ordinary prefix location.
    for (size_t i = 0; i < server.locations.size(); ++i)
    {
        const LocationConfig &candidate = server.locations[i];
        const std::string &prefix = candidate.path;

        if (prefix.empty())
            continue;

        // Skip extension wildcard locations.
        if (prefix.size() > 2 &&
            prefix[0] == '/' && prefix[1] == '*')
            continue;

        if (uri.compare(0, prefix.size(), prefix) != 0)
            continue;

        if (prefix != "/" &&
            prefix[prefix.size() - 1] != '/' &&
            uri.size() > prefix.size() &&
            uri[prefix.size()] != '/')
            continue;

        if (resourceLocation == NULL ||
            prefix.size() > bestLength)
        {
            resourceLocation = &candidate;
            bestLength = prefix.size();
        }
    }

    if (resourceLocation == NULL)
        resourceLocation = &location;

    // Build the requested resource path, but do not require it to exist.
    return HandlerUtils::buildResourcePath(
        request, server, *resourceLocation, scriptPath);
}

std::vector<std::string> CgiEnvironment::build(
	const Request &request,
	const std::string &scriptPath,
	const ServerConfig &server,
	const LocationConfig &location,
	int clientFd)
{
	std::vector<std::string> environment;
	const std::string path = uriPath(request.getTarget());
	const std::string query = queryString(request.getTarget());
	std::ostringstream value;

	environment.push_back("AUTH_TYPE=");
	environment.push_back("GATEWAY_INTERFACE=CGI/1.1");
	environment.push_back("PATH_INFO=" + path);
	environment.push_back("PATH_TRANSLATED=" +
		(location.root.empty() ? server.root : location.root) + path);
	environment.push_back("QUERY_STRING=" + query);
	environment.push_back("REQUEST_METHOD=" + request.getMethod());
	environment.push_back("SCRIPT_NAME=" + path);
	environment.push_back("SCRIPT_FILENAME=" + scriptPath);
	environment.push_back("REQUEST_URI=" + request.getTarget());
	environment.push_back("DOCUMENT_ROOT=" +
		(location.root.empty() ? server.root : location.root));
	environment.push_back("SERVER_PROTOCOL=" + request.getVersion());
	environment.push_back("SERVER_SOFTWARE=webserv/1.0");
	environment.push_back("SERVER_NAME=" +
		(server.serverName.empty() ? server.host : server.serverName));

	value.str("");
	value << server.port;
	environment.push_back("SERVER_PORT=" + value.str());

	value.str("");
	value << request.getBody().size();
	environment.push_back("CONTENT_LENGTH=" + value.str());
	environment.push_back("CONTENT_TYPE=" + request.getHeader("content-type"));

	/* The socket peer is the authoritative source for REMOTE_ADDR/PORT. */
	struct sockaddr_storage peer;
	socklen_t peerLength = sizeof(peer);
	std::string remoteAddress;
	std::string remotePort;
	if (getpeername(clientFd, reinterpret_cast<struct sockaddr *>(&peer),
					&peerLength) == 0)
	{
		char address[INET6_ADDRSTRLEN];
		if (peer.ss_family == AF_INET)
		{
			struct sockaddr_in *ipv4 = reinterpret_cast<struct sockaddr_in *>(&peer);
			if (inet_ntop(AF_INET, &ipv4->sin_addr, address, sizeof(address)))
				remoteAddress = address;
			value.str("");
			value << ntohs(ipv4->sin_port);
			remotePort = value.str();
		}
		else if (peer.ss_family == AF_INET6)
		{
			struct sockaddr_in6 *ipv6 = reinterpret_cast<struct sockaddr_in6 *>(&peer);
			if (inet_ntop(AF_INET6, &ipv6->sin6_addr, address, sizeof(address)))
				remoteAddress = address;
			value.str("");
			value << ntohs(ipv6->sin6_port);
			remotePort = value.str();
		}
	}
	environment.push_back("REMOTE_ADDR=" + remoteAddress);
	environment.push_back("REMOTE_PORT=" + remotePort);
	environment.push_back("REMOTE_HOST=" + remoteAddress);
	environment.push_back("REMOTE_IDENT=");
	environment.push_back("REMOTE_USER=");

	const std::map<std::string, std::string> &headers = request.getHeaders();
	for (std::map<std::string, std::string>::const_iterator it = headers.begin();
		 it != headers.end(); ++it)
	{
		std::string name = it->first;
		for (size_t i = 0; i < name.size(); ++i)
			name[i] = static_cast<char>(std::tolower(
				static_cast<unsigned char>(name[i])));
		if (name == "content-type" || name == "content-length" || name == "proxy")
			continue;
		environment.push_back("HTTP_" + upperHeaderName(name) + "=" + it->second);
	}
	return environment;
}
