#include "../../../include/protocol/handlers/HandlerUtils.hpp"
#include <iostream>

static int hexValue(char c)
{
	if (c >= '0' && c <= '9')
		return c - '0';
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

std::string HandlerUtils::uriPath(const Request &request)
{
	std::string target = request.getTarget();
	size_t query = target.find('?');

	if (query != std::string::npos)
		target.erase(query);

	std::string decoded;
	decoded.reserve(target.size());
	for (size_t i = 0; i < target.size(); ++i)
	{
		if (target[i] != '%')
		{
			decoded += target[i];
			continue;
		}
		if (i + 2 >= target.size())
			return std::string();
		int high = hexValue(target[i + 1]);
		int low = hexValue(target[i + 2]);
		if (high < 0 || low < 0 || (high == 0 && low == 0))
			return std::string();
		decoded += static_cast<char>((high << 4) | low);
		i += 2;
	}
	return decoded;
}

bool HandlerUtils::hasUnsafeSegment(const std::string &path)
{
	size_t start = 0;

	while (start <= path.size())
	{
		size_t end = path.find('/',start);
		std::string segment;

		if (end == std::string::npos)
			segment = path.substr(start);
		else
			segment = path.substr(start, end - start);

		if (segment == "." || segment == "..")
			return(true);
		if (end == std::string::npos)
			break;

		start = end +1;
	}
	return(false);
}


bool HandlerUtils::buildResourcePath(const Request &request,
	const ServerConfig &server,
	const LocationConfig &location,
	std::string &filePath)
{
	std::string uri = uriPath(request);
	if (uri.empty() || uri[0] != '/' || hasUnsafeSegment(uri))
	{
		return false;
	}

	std::string root = location.root.empty()
		? server.root : location.root;

	std::string relative = uri;

	if (!location.root.empty())
	{
		std::string locationPath = location.path;

		if (locationPath.size() > 1 &&
			locationPath[locationPath.size() - 1] == '/')
			locationPath.erase(locationPath.size() - 1);

		if (uri.compare(0, locationPath.size(), locationPath) != 0)
		{
			return false;
		}

		if (uri.size() > locationPath.size() &&
			uri[locationPath.size()] != '/')
		{
			return false;
		}

		relative = uri.substr(locationPath.size());
	}

	while (!relative.empty() && relative[0] == '/')
		relative.erase(0, 1);

	filePath = root;

	if (!filePath.empty() && filePath[filePath.size() - 1] != '/')
		filePath += '/';

	filePath += relative;

	return true;
}


HandlerUtils::UploadPathResult HandlerUtils::buildUploadPath(
	const Request &request,
	const LocationConfig &location,
	std::string &filePath)
{
	if (location.uploadPath.empty())
		return UPLOAD_PATH_NOT_CONFIGURED;

	std::string uri = uriPath(request);

	if (uri.empty() || uri[0] != '/' || hasUnsafeSegment(uri))
		return UPLOAD_PATH_INVALID;

	std::string prefix = location.path;
	if (prefix.empty())
		prefix = "/";

	std::string filename;

	if (prefix == "/")
	{
		filename = uri.substr(1);
	}
	else
	{
	if (uri == prefix)
	{
		filename = prefix.substr(prefix.find_last_of('/') + 1);
	}
	else
	{
		if (uri.compare(0, prefix.size(), prefix) != 0)
			return UPLOAD_PATH_INVALID;

		if (uri[prefix.size()] != '/')
			return UPLOAD_PATH_INVALID;

		filename = uri.substr(prefix.size() + 1);
	}
}

	if (filename.empty() ||
		filename.find('/') != std::string::npos ||
		filename == "." || filename == "..")
		return UPLOAD_PATH_INVALID;

	for (size_t i = 0; i < filename.size(); ++i)
	{
		if (std::iscntrl(static_cast<unsigned char>(filename[i])))
			return UPLOAD_PATH_INVALID;
	}

	filePath = location.uploadPath;

	if (filePath[filePath.size() - 1] != '/')
		filePath += '/';

	filePath += filename;

	return UPLOAD_PATH_OK;
}

bool HandlerUtils::closeConnection(const Request &request)
{
	std::string connection = request.getHeader("connection");

	for (size_t i = 0; i <connection.size(); ++i)
	{
		connection[i] = static_cast<char>(std::tolower(static_cast<unsigned char>(connection[i])));
	}

	if (request.getVersion() == "HTTP/1.0" || request.getVersion() == "HTTP/1.1")
		return connection != "keep-alive";
	return(connection == "close");
}

std::string HandlerUtils::contentType(const std::string &path)
{
	size_t dot = path.find_last_of('.');
	if (dot == std::string::npos)
		return("application/octet-stream");
	std::string extension = path.substr(dot);
	for (size_t i = 0; i < extension.size(); ++i)
	{
		extension[i] = static_cast<char>(std::tolower(static_cast<unsigned char>(extension[i])));
	}
	if (extension == ".html" || extension == ".htm")
		return "text/html";
	if (extension == ".css")
		return "text/css";
	if (extension == ".js")
		return "application/javascript";
	if (extension == ".txt")
		return "text/plain";
	if (extension == ".json")
		return "application/json";
	if (extension == ".png")
		return "image/png";
	if (extension == ".jpg" || extension == ".jpeg")
		return "image/jpeg";
	if (extension == ".gif")
		return "image/gif";
	if (extension == ".svg")
		return "image/svg+xml";
	return("application/octet-stream");
}
