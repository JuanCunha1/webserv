#include "network/Server.hpp"

static volatile sig_atomic_t g_running = 1;

static void handleSignal(int signal)
{
	(void)signal;
	g_running = 0;
}

void Server::setupSignals()
{
	std::signal(SIGINT, handleSignal);
	std::signal(SIGTERM, handleSignal);
	std::signal(SIGPIPE, SIG_IGN);
}

Server::Server()
	: _sockets(),
	  _clients(),
	  _pollFds(),
	  _serverConfigs(),
	  _cgiManager()
{
}

Server::Server(std::vector<ServerConfig> serverConfigs)
	: _sockets(),
	  _clients(),
	  _pollFds(),
	  _serverConfigs(serverConfigs),
	  _cgiManager()
{
}

Server::~Server()
{
	for (std::vector<Client *>::iterator it = _clients.begin();
		 it != _clients.end(); ++it)
		delete *it;

	for (std::vector<Socket *>::iterator it = _sockets.begin();
		 it != _sockets.end(); ++it)
		delete *it;

	_clients.clear();
	_sockets.clear();
	_pollFds.clear();
}

void Server::start()
{
	for (size_t i = 0; i < _serverConfigs.size(); ++i)
	{
		const ServerConfig &config = _serverConfigs[i];

		std::cout << "Starting server on " << config.host
				  << ":" << config.port << std::endl;

		if (hasListeningSocket(config.host, config.port))
			continue;

		Socket *socket = new Socket(config.port, config.host);
		try
		{
			socket->create();
			socket->setReuseAddr();
			socket->setNonBlocking();
			socket->bindSocket();
			socket->listenSocket();
			addListeningSocket(socket);
		}
		catch (...)
		{
			delete socket;
			throw;
		}
	}

	std::cout << "Server started with " << _sockets.size()
			  << " listening socket(s)" << std::endl;
}

void Server::addListeningSocket(Socket *socket)
{
	struct pollfd pfd;

	pfd.fd = socket->getFd();
	pfd.events = POLLIN;
	pfd.revents = 0;

	_pollFds.push_back(pfd);
	try
	{
		_sockets.push_back(socket);
	}
	catch (...)
	{
		_pollFds.pop_back();
		throw;
	}
}

Socket *Server::findListeningSocket(int fd)
{
	for (size_t i = 0; i < _sockets.size(); ++i)
	{
		if (_sockets[i]->getFd() == fd)
			return _sockets[i];
	}
	return NULL;
}

void Server::run()
{
	while (g_running)
	{
		struct pollfd *fds = NULL;
		if (!_pollFds.empty())
			fds = &_pollFds[0];

		int result = poll(
			fds,
			static_cast<nfds_t>(_pollFds.size()),
			1000
		);

		if (result == -1)
		{
			if (errno == EINTR)
				continue;
			throw std::runtime_error("poll() failed");
		}

		if (result > 0)
		{
			size_t i = 0;
			while (g_running && i < _pollFds.size())
			{
				if (_pollFds[i].revents == 0)
				{
					++i;
					continue;
				}

				bool removed = handlePollEvent(i);
				if (!removed)
					++i;
			}
		}

		checkTimeouts();
	}

	std::cout << "\nShutting down server..." << std::endl;
}

bool Server::isListeningSocket(int fd) const
{
	for (size_t i = 0; i < _sockets.size(); ++i)
	{
		if (_sockets[i]->getFd() == fd)
			return true;
	}
	return false;
}

void Server::handleServerError(size_t index)
{
	if (index >= _pollFds.size())
		return;

	int fd = _pollFds[index].fd;
	std::cerr << "Error on listening socket fd " << fd << std::endl;

	for (std::vector<Socket *>::iterator it = _sockets.begin();
		 it != _sockets.end(); ++it)
	{
		if ((*it)->getFd() == fd)
		{
			delete *it;
			_sockets.erase(it);
			break;
		}
	}

	_pollFds.erase(_pollFds.begin() + index);
}

bool Server::handlePollEvent(size_t index)
{
	if (index >= _pollFds.size())
		return false;

	int fd = _pollFds[index].fd;
	short revents = _pollFds[index].revents;

	if (isListeningSocket(fd))
	{
		if (revents & (POLLERR | POLLHUP | POLLNVAL))
		{
			handleServerError(index);
			return true;
		}

		if (revents & POLLIN)
			handleServerEvent(index);

		return false;
	}

	if (isCgiFd(fd))
	{
		handleCgiEvent(index);
		return findPollFd(fd) == -1;
	}

	handleClientEvent(index);
	return findPollFd(fd) == -1;
}

int Server::findPollFd(int fd) const
{
	for (size_t i = 0; i < _pollFds.size(); ++i)
	{
		if (_pollFds[i].fd == fd)
			return static_cast<int>(i);
	}
	return -1;
}

void Server::handleServerEvent(size_t index)
{
	if (index >= _pollFds.size())
		return;

	int fd = _pollFds[index].fd;
	for (size_t i = 0; i < _sockets.size(); ++i)
	{
		if (_sockets[i]->getFd() == fd)
		{
			addClient(i);
			return;
		}
	}
}

void Server::handleClientEvent(size_t index)
{
	if (index >= _pollFds.size())
		return;

	int fd = _pollFds[index].fd;
	short revents = _pollFds[index].revents;

	if (revents & POLLNVAL)
	{
		removeClient(index);
		return;
	}

	if (revents & (POLLIN | POLLHUP))
	{
		int currentIndex = findPollFd(fd);
		if (currentIndex != -1)
			handleClientRead(static_cast<size_t>(currentIndex));
	}

	int currentIndex = findPollFd(fd);
	if (currentIndex == -1)
		return;

	if (revents & POLLOUT)
		handleClientWrite(static_cast<size_t>(currentIndex));

	currentIndex = findPollFd(fd);
	if (currentIndex == -1)
		return;

	/* POLLERR is treated as a fatal socket condition. */
	if (revents & POLLERR)
	{
		std::cerr << "Client socket error: " << fd << std::endl;
		removeClient(static_cast<size_t>(currentIndex));
	}
}

static std::string lowerString(const std::string &value)
{
	std::string result(value);
	for (size_t i = 0; i < result.size(); ++i)
		result[i] = static_cast<char>(std::tolower(
			static_cast<unsigned char>(result[i])));
	return result;
}

static std::string hostWithoutPort(const std::string &host)
{
	std::string value = lowerString(host);
	if (!value.empty() && value[0] == '[')
	{
		size_t end = value.find(']');
		if (end != std::string::npos)
			return value.substr(0, end + 1);
	}
	size_t colon = value.find(':');
	if (colon != std::string::npos)
		value.erase(colon);
	return value;
}

static bool methodIsSupported(const std::string &method)
{
	return method == "GET" || method == "POST" || method == "DELETE" || method == "HEAD";
}

/* Case-insensitive comma-separated Connection header token lookup. */
static bool hasConnectionToken(const std::string &value,
	const std::string &wanted)
{
	std::string lower = lowerString(value);
	size_t start = 0;
	while (start <= lower.size())
	{
		size_t comma = lower.find(',', start);
		std::string token = lower.substr(start,
			comma == std::string::npos ? std::string::npos : comma - start);
		size_t first = token.find_first_not_of(" \t");
		if (first != std::string::npos)
		{
			size_t last = token.find_last_not_of(" \t");
			if (token.substr(first, last - first + 1) == wanted)
				return true;
		}
		if (comma == std::string::npos)
			break;
		start = comma + 1;
	}
	return false;
}

static bool requestWantsClose(const Request &request)
{
	const std::string connection = request.getHeader("connection");
	if (hasConnectionToken(connection, "close"))
		return true;
	if (request.getVersion() == "HTTP/1.0")
		return !hasConnectionToken(connection, "keep-alive");
	return false;
}

static bool readConfiguredErrorPage(const ServerConfig &server, int status ,std::string &boddy, std::string &contentType)
{
	std::map<int, std::string>::const_iterator page = server.errorPages.find(status);
	if (page == server.errorPages.end() || page->second.empty()  || page->second[0] != '/' || HandlerUtils::hasUnsafeSegment(page->second))
		return(false);
	std::string path = server.root;
	if(!path.empty() && path[path.size() - 1] != '/')
		path += '/';
	path += page->second.substr(1);
	struct stat info;
	if (stat(path.c_str(), &info) == -1 || !S_ISREG(info.st_mode))
		return(false);
	int fd = open(path.c_str(), O_RDONLY);
	if (fd == -1)
		return false;
	char buffer[4096];
	while (true)
	{
		ssize_t bytesRead = read(fd, buffer,  sizeof(buffer));
		if (bytesRead > 0)
			boddy.append(buffer, static_cast<size_t>(bytesRead));
		else if (bytesRead == 0)
			break;
		else
		{
			close(fd);
			return false;
		}
	}
	if (close(fd) == -1)
		return false;
	contentType = HandlerUtils::contentType(path);
	return true;

}

static void applyConfiguredErrorPage(Response &response, const ServerConfig *server)
{
	if (server == NULL || response.getStatus() < 400)
		return;
	std::map<int, std::string>::const_iterator configuredPage = server->errorPages.find(response.getStatus());
	if (configuredPage == server->errorPages.end())
		return;
	std::string body;
	std::string contentType;
	if (!readConfiguredErrorPage(*server ,response.getStatus(), body ,contentType))
	{
		std::cerr << "Unable to load configured error page " << configuredPage->second << " for stus " <<response.getStatus() << std::endl;
		return;
	}
	std::map<std::string, std::string> headers = response.getHeaders();
	std::ostringstream length;
	length << body.size();
	headers["Content-Length"] = length.str();
	headers["Content-Type"] = contentType;
	response = Response(response.getStatus(), response.getReason(), response.getVersion(), headers, body);
}

void Server::handleClientRead(size_t index)
{
	if (index >= _pollFds.size())
		return;

	int fd = _pollFds[index].fd;
	Client *client = findClient(fd);
	if (client == NULL)
	{
		removeClient(index);
		return;
	}

	Client::IOResult ioResult = client->receive();
	if (ioResult == Client::IO_ERROR)
	{
		removeClient(index);
		return;
	}

	if (ioResult == Client::IO_CLOSED)
	{
		if (_cgiManager.findCgiByClient(fd) != NULL)
		{
			removeClient(index);
			return;
		}
		client->setReadClosed(true);
		_pollFds[index].events &= ~POLLIN;
	}

	if (client->hasRequestError() || client->hasCompleteRequest())
	{

		processClientRequest(index);
		return;
	}

	/* A peer half-close with an incomplete request cannot be completed. */
	if (ioResult == Client::IO_CLOSED)
		removeClient(index);
}

/* Build one response, then stop reading until that response has drained. */
void Server::processClientRequest(size_t index)
{

	if (index >= _pollFds.size())
		return;
	int fd = _pollFds[index].fd;
	Client *client = findClient(fd);
	if (client == NULL || !client->beginRequestHandling())
		return;

	Response response;
	bool closeConnection = false;
	ServerConfig *errorPageServer = findServerConfig(client->getServerPort());

	if (client->hasRequestError())
	{
		const std::string &message = client->getRequestError();
		int status = (message.find("too large") != std::string::npos)
			? 413 : 400;
		const char *reason = (status == 413)
			? "Payload Too Large" : "Bad Request";
		response = ResponseBuilder::error("HTTP/1.1", status, reason);
		closeConnection = true;
	}
	else
	{

		const Request &request = client->getRequest();

		const std::string version = request.getVersion().empty()
			? "HTTP/1.1" : request.getVersion();
		closeConnection = requestWantsClose(request);

		if (client->isReadClosed())
			closeConnection = true;

		if (version == "HTTP/1.1" && request.getHeader("host").empty())
			response = ResponseBuilder::error(version, 400, "Bad Request");
		else
		{

			ServerConfig *selectedServer = NULL;
			ServerConfig *defaultServer = NULL;
			std::string requestedHost = hostWithoutPort(
				request.getHeader("host"));

			for (size_t i = 0; i < _serverConfigs.size(); ++i)
			{
				if (_serverConfigs[i].port != client->getServerPort())
					continue;
				if (defaultServer == NULL)
					defaultServer = &_serverConfigs[i];
				if (!requestedHost.empty()
					&& lowerString(_serverConfigs[i].serverName) == requestedHost)
				{
					selectedServer = &_serverConfigs[i];
					break;
				}
			}
			if (selectedServer == NULL)
				selectedServer = defaultServer;
			if (selectedServer != NULL)
				errorPageServer = selectedServer;

			if (selectedServer == NULL)
				response = ResponseBuilder::error(version, 500,
					"Internal Server Error");
			else
			{
				LocationConfig fallbackLocation;
				fallbackLocation.path = "/";
				fallbackLocation.root = selectedServer->root;
				fallbackLocation.index = selectedServer->index;
				fallbackLocation.allowedMethods.push_back("GET");
				fallbackLocation.allowedMethods.push_back("POST");
				fallbackLocation.allowedMethods.push_back("DELETE");

				LocationConfig *location = findLocation(
					*selectedServer, request.getTarget());
				if (location == NULL)
					location = &fallbackLocation;
				std::size_t effectiveMaxBodySize = selectedServer->maxBodySize;

				if (location->hasMaxBodySize)
					effectiveMaxBodySize = location->maxBodySize;

				if (effectiveMaxBodySize != 0 &&
					request.getBody().size() > effectiveMaxBodySize)
				{
					response = ResponseBuilder::error(
						version, 413, "Payload Too Large");
				}
				else if (!methodIsSupported(request.getMethod()))
				{
					response = ResponseBuilder::error(
						version, 501, "Not Implemented");
				}
				else
				{

					bool methodAllowed = location->allowedMethods.empty();
					for (size_t i = 0; i < location->allowedMethods.size(); ++i)
					{
						if (location->allowedMethods[i] == request.getMethod())
						{
							methodAllowed = true;
							break;
						}
					}
					if (!methodAllowed)
						response = ResponseBuilder::error(version, 405,
							"Method Not Allowed");
					else
					{

						std::string cgiExtension;
						if (CgiEnvironment::isCgiRequest(
								request, *location, cgiExtension))
						{

							std::string interpreter;
							std::string scriptPath;
							if (!CgiEnvironment::findInterpreter(
									*location, cgiExtension, interpreter) ||
								access(interpreter.c_str(), X_OK) == -1)
								{
								response = ResponseBuilder::error(version, 500,
									"CGI Interpreter Error");
								}
							else if (!CgiEnvironment::resolveScriptPath(
									request, *selectedServer, *location, scriptPath))
							{
								response = ResponseBuilder::error(version, 404,
								"CGI Script Not Found");
							}
							else
							{
								std::vector<std::string> cgiEnvironment =
									CgiEnvironment::build(request, scriptPath,
										*selectedServer, *location, fd);
								if (cgiEnvironment.empty())
									response = ResponseBuilder::error(version, 500,
										"CGI Environment Error");
								else if (startCgi(fd, interpreter, scriptPath,
										cgiEnvironment, request.getBody()))
									return;
								else
									response = ResponseBuilder::error(version, 502,
										"Bad Gateway");
						}
					}
					else if (request.getMethod() == "GET")
						response = GetHandler::handle(request, *selectedServer, *location);
					else if (request.getMethod() == "POST")
					{

						response = PostHandler::handle(request, *location);
					}
					else if (request.getMethod() == "DELETE")
						response = DeleteHandler::handle(request, *location);
					}
				}
			}
		}
	}

	/* Errors generated above may request close; preserve HTTP semantics. */
	if (response.getStatus() >= 400 && client->hasRequestError())
		closeConnection = true;
	if (client->isReadClosed())
		closeConnection = true;

	applyConfiguredErrorPage(response, errorPageServer);

	std::map<std::string, std::string> headers = response.getHeaders();
	headers["Connection"] = closeConnection ? "close" : "keep-alive";
	const bool headRequest = !client->hasRequestError()
		&& client->getRequest().getMethod() == "HEAD";
	const std::string wireBody = headRequest ? "" : response.getBody();

	Response wireResponse(response.getStatus(), response.getReason(),
		response.getVersion(), headers, wireBody);
	client->setResponse(wireResponse.toString());
	client->setShouldClose(closeConnection);

	/* Do not read another request while this response is pending. */
	int currentIndex = findPollFd(fd);
	if (currentIndex != -1)
	{
		_pollFds[static_cast<size_t>(currentIndex)].events &= ~POLLIN;
		_pollFds[static_cast<size_t>(currentIndex)].events |= POLLOUT;
	}
}

void Server::handleClientWrite(size_t index)
{
	if (index >= _pollFds.size())
		return;

	int fd = _pollFds[index].fd;
	Client *client = findClient(fd);
	if (client == NULL)
	{
		removeClient(index);
		return;
	}

	Client::IOResult result = client->sendData();
	if (result == Client::IO_ERROR || result == Client::IO_CLOSED)
	{
		removeClient(index);
		return;
	}

	/* A partial send is not an error: wait for another POLLOUT event. */
	if (result == Client::IO_WOULD_BLOCK || client->hasDataToSend())
	{
		int currentIndex = findPollFd(fd);
		if (currentIndex != -1)
			_pollFds[static_cast<size_t>(currentIndex)].events |= POLLOUT;
		return;
	}

	int currentIndex = findPollFd(fd);
	if (currentIndex == -1)
		return;
	_pollFds[static_cast<size_t>(currentIndex)].events &= ~POLLOUT;

	if (client->shouldClose() || client->isReadClosed())
	{
		removeClient(static_cast<size_t>(currentIndex));
		return;
	}

	/* Response finished: reset request state but retain pipelined bytes. */
	client->prepareNextRequest();
	currentIndex = findPollFd(fd);
	if (currentIndex == -1)
		return;
	if (client->hasRequestError() || client->hasCompleteRequest())
	{

		processClientRequest(static_cast<size_t>(currentIndex));
		return;
	}

	/* No complete buffered request: wait for more bytes from the socket. */
	_pollFds[static_cast<size_t>(currentIndex)].events |= POLLIN;
}

bool Server::startCgi(
	int clientFd,
	const std::string &interpreter,
	const std::string &scriptPath,
	const std::vector<std::string> &environment,
	const std::string &requestBody)
{
	Client *client = findClient(clientFd);
	int clientIndex = findPollFd(clientFd);
	if (client == NULL || clientIndex < 0)
		return false;

	CgiHandler *handler = NULL;
	try
	{
		handler = new CgiHandler(CGI_MAX_OUTPUT);
		handler->start(interpreter, scriptPath, environment, requestBody);
		if (!_cgiManager.add(clientFd, handler))
		{
			delete handler;
			return false;
		}
	}
	catch (...)
	{
		delete handler;
		return false;
	}

	try
	{
		int inputFd = handler->getStdinFd();
		int outputFd = handler->getStdoutFd();

		if (inputFd >= 0)
		{
			struct pollfd inputPoll;
			inputPoll.fd = inputFd;
			inputPoll.events = POLLOUT;
			inputPoll.revents = 0;
			_pollFds.push_back(inputPoll);
		}

		if (outputFd >= 0)
		{
			struct pollfd outputPoll;
			outputPoll.fd = outputFd;
			outputPoll.events = POLLIN;
			outputPoll.revents = 0;
			_pollFds.push_back(outputPoll);
		}
	}
	catch (...)
	{
		removeCgiPollFds(handler);
		CgiTask *task = _cgiManager.findCgiByClient(clientFd);
		if (task != NULL)
		{
			handler->terminate();
			_cgiManager.remove(task);
		}
		return false;
	}

	client->setShouldClose(true);
	clientIndex = findPollFd(clientFd);
	if (clientIndex >= 0)
		_pollFds[static_cast<size_t>(clientIndex)].events = 0;

	return true;
}

void Server::removePollFdByFd(int fd)
{
	if (fd < 0)
		return;
	for (size_t i = 0; i < _pollFds.size(); ++i)
	{
		if (_pollFds[i].fd == fd)
		{
			_pollFds.erase(_pollFds.begin() + i);
			return;
		}
	}
}

void Server::removeCgiPollFds(CgiHandler *handler)
{
	if (handler == NULL)
		return;
	int inputFd = handler->getStdinFd();
	int outputFd = handler->getStdoutFd();
	removePollFdByFd(inputFd);
	if (outputFd != inputFd)
		removePollFdByFd(outputFd);
}

void Server::handleCgiEvent(size_t index)
{
	if (index >= _pollFds.size())
		return;

	const int pipeFd = _pollFds[index].fd;
	const short events = _pollFds[index].revents;

	CgiTask *task = _cgiManager.findCgiByFd(pipeFd);
	if (task == NULL)
	{
		removePollFdByFd(pipeFd);
		return;
	}

	CgiHandler *handler = task->getHandler();
	if (events & POLLNVAL)
	{
		finishCgi(task, 502);
		return;
	}

	if (pipeFd == handler->getStdinFd())
	{
		/* A CGI program may legitimately close stdin without reading all input. */
		if (events & (POLLHUP | POLLERR))
		{
			handler->closeStdin();
			removePollFdByFd(pipeFd);
		}
		else if (events & POLLOUT)
		{
			CgiHandler::IOResult result = handler->handleStdinWritable();
			if (result == CgiHandler::IO_ERROR ||
				result == CgiHandler::IO_OUTPUT_LIMIT)
			{
				finishCgi(task, 502);
				return;
			}
			if (result == CgiHandler::IO_CLOSED)
				removePollFdByFd(pipeFd);
		}
	}
	else if (pipeFd == handler->getStdoutFd())
	{
		if (events & POLLERR)
		{
			finishCgi(task, 502);
			return;
		}
		if (events & (POLLIN | POLLHUP))
		{
			CgiHandler::IOResult result = handler->handleStdoutReadable();
			if (result == CgiHandler::IO_ERROR ||
				result == CgiHandler::IO_OUTPUT_LIMIT)
			{
				finishCgi(task, 502);
				return;
			}
			if (result == CgiHandler::IO_CLOSED)
				removePollFdByFd(pipeFd);
		}
	}

	try
	{
		handler->checkChildStatus();
	}
	catch (...)
	{
		std::cerr << "[CGI DEBUG] checkChildStatus failed"
			  << std::endl;
		finishCgi(task, 502);
		return;
	}

	if (handler->isFailed())
	{
		finishCgi(task, 502);
		return;
	}
	if (handler->isComplete())
		finishCgi(task, 0);
}

void Server::finishCgi(CgiTask *task, int errorStatus)
{
	if (task == NULL)
		return;

	const int clientFd = task->getClientFd();
	CgiHandler *handler = task->getHandler();
	std::string responseText;

	if (errorStatus == 0)
	{
		if (handler->finalize())
			responseText = handler->getHttpResponse();
		else
			errorStatus = 502;
	}

	if (errorStatus != 0)
	{
		handler->terminate();
		const char *reason = errorStatus == 504
			? "Gateway Timeout" : "Bad Gateway";
		responseText = ResponseBuilder::error(
			"HTTP/1.1", errorStatus, reason).toString();
	}

	removeCgiPollFds(handler);
	_cgiManager.remove(task);

	Client *client = findClient(clientFd);
	int clientIndex = findPollFd(clientFd);
	if (client == NULL || clientIndex < 0)
		return;

	client->setResponse(responseText);
	client->setShouldClose(true);
	_pollFds[static_cast<size_t>(clientIndex)].events = POLLOUT;

}

void Server::checkCgiTasks(std::time_t now)
{
	size_t i = 0;
	while (i < _cgiManager.size())
	{
		CgiTask *task = _cgiManager.at(i);
		if (task == NULL)
		{
			++i;
			continue;
		}

		CgiHandler *handler = task->getHandler();
		bool statusOk = true;
		try
		{
			handler->checkChildStatus();
		}
		catch (...)
		{
			statusOk = false;
		}

		if (!statusOk || handler->isFailed())
		{
			finishCgi(task, 502);
			continue;
		}
		if (!handler->isComplete() && handler->getStartTime() > 0 &&
			now - handler->getStartTime() >= CGI_TIMEOUT)
		{
			finishCgi(task, 504);
			continue;
		}

		if (handler->isComplete())
		{
			finishCgi(task, 0);
			continue;
		}
		++i;
	}
}

bool Server::isCgiFd(int fd) const
{
	return _cgiManager.findCgiByFd(fd) != NULL;
}

ServerConfig *Server::findServerConfig(int port)
{
	for (size_t i = 0; i < _serverConfigs.size(); ++i)
	{
		if (_serverConfigs[i].port == port)
			return &_serverConfigs[i];
	}
	return NULL;
}
LocationConfig *Server::findLocation(ServerConfig &server,
	const std::string &uri)
{
	std::string path = uri;
	size_t query = path.find('?');

	if (query != std::string::npos)
		path.erase(query);

	LocationConfig *bestPrefix = NULL;
	size_t bestPrefixLength = 0;

	LocationConfig *bestWildcard = NULL;
	size_t bestWildcardLength = 0;

	for (size_t i = 0; i < server.locations.size(); ++i)
	{
		const std::string &prefix = server.locations[i].path;

		if (prefix.empty())
			continue;

		// Extension wildcard: /*.bla
		if (prefix.size() > 2 &&
			prefix[0] == '/' && prefix[1] == '*')
		{
			std::string extension = prefix.substr(2);

			if (path.size() >= extension.size() &&
				path.compare(path.size() - extension.size(),
							 extension.size(), extension) == 0)
			{
				if (bestWildcard == NULL ||
					extension.size() > bestWildcardLength)
				{
					bestWildcard = &server.locations[i];
					bestWildcardLength = extension.size();
				}
			}
			continue;
		}

		// Ordinary prefix location.
		std::string normalizedPrefix = prefix;

		if (normalizedPrefix.size() > 1 &&
			normalizedPrefix[normalizedPrefix.size() - 1] == '/')
			normalizedPrefix.erase(normalizedPrefix.size() - 1);

		size_t length = normalizedPrefix.size();

		if (path.compare(0, length, normalizedPrefix) != 0)
			continue;

		if (normalizedPrefix != "/" &&
			path.size() > length &&
			path[length] != '/')
			continue;

		if (bestPrefix == NULL || length > bestPrefixLength)
		{
			bestPrefix = &server.locations[i];
			bestPrefixLength = length;
		}
	}
	// Extension wildcard takes priority over prefix locations.
	if (bestWildcard != NULL)
		return bestWildcard;

	return bestPrefix;
}

Client *Server::findClient(int fd)
{
	for (size_t i = 0; i < _clients.size(); ++i)
	{
		if (_clients[i]->getFd() == fd)
			return _clients[i];
	}
	return NULL;
}

void Server::removeClient(size_t index)
{
	if (index >= _pollFds.size())
		return;

	int fd = _pollFds[index].fd;
	if (isListeningSocket(fd))
		return;

			CgiTask *cgiTask = _cgiManager.findCgiByClient(fd);
	if (cgiTask != NULL)
	{
		CgiHandler *handler = cgiTask->getHandler();
		removeCgiPollFds(handler);
		handler->terminate();
		_cgiManager.remove(cgiTask);
		int clientIndex = findPollFd(fd);
		if (clientIndex < 0)
			return;
		index = static_cast<size_t>(clientIndex);
	}
	for (std::vector<Client *>::iterator it = _clients.begin();
		 it != _clients.end(); ++it)
	{
		if ((*it)->getFd() == fd)
		{
			delete *it;
			_clients.erase(it);
			break;
		}
	}

	_pollFds.erase(_pollFds.begin() + index);
}

void Server::addClient(size_t socketIndex)
{
	if (socketIndex >= _sockets.size())
		return;

	Socket *listeningSocket = _sockets[socketIndex];
	int clientFd = listeningSocket->acceptConnection();
	if (clientFd == -1)
		return;

	if (fcntl(clientFd, F_SETFL, O_NONBLOCK) == -1)
	{
		close(clientFd);
		throw std::runtime_error(
			"Failed to set client socket non-blocking"
		);
	}
	size_t configIndex = 0;
	while (configIndex < _serverConfigs.size())
	{
		if (_serverConfigs[configIndex].host == listeningSocket->getHost()
			&& _serverConfigs[configIndex].port == listeningSocket->getPort())
			break;
		++configIndex;
	}

	if (configIndex == _serverConfigs.size())
	{
		close(clientFd);
		throw std::runtime_error(
			"No server configuration found for listening socket"
		);
	}

	Client *client = NULL;
	try
	{
		client = new Client(
			clientFd,
			listeningSocket->getPort(),
			_serverConfigs[configIndex].maxBodySize
		);
	}
	catch (...)
	{
		close(clientFd);
		throw;
	}

	try
	{
		_clients.push_back(client);
	}
	catch (...)
	{
		delete client;
		throw;
	}

	struct pollfd clientPollFd;
	clientPollFd.fd = clientFd;
	clientPollFd.events = POLLIN;
	clientPollFd.revents = 0;

	try
	{
		_pollFds.push_back(clientPollFd);
	}
	catch (...)
	{
		_clients.pop_back();
		delete client;
		throw;
	}
}

bool Server::hasListeningSocket(const std::string &host, int port) const
{
	for (size_t i = 0; i < _sockets.size(); ++i)
	{
		if (_sockets[i]->getHost() == host
			&& _sockets[i]->getPort() == port)
			return true;
	}
	return false;
}

void Server::checkTimeouts()
{
	std::time_t now = std::time(NULL);

	for (size_t i = 0; i < _clients.size(); ++i)
	{
		Client *client = _clients[i];
		if (client->shouldClose())
			continue;

		if (!client->isTimedOut(now, CLIENT_TIMEOUT))
			continue;

		int fd = client->getFd();
		int pollIndex = findPollFd(fd);
		if (pollIndex == -1)
			continue;

		if (client->hasDataToSend())
		{
			/* Preserve a response already being sent; close after it drains. */
			client->setShouldClose(true);
			_pollFds[pollIndex].events |= POLLOUT;
			continue;
		}

		/* TODO: Generate the configured 408 error page when error pages exist. */

		Response response = ResponseBuilder::error(client->getRequest().getVersion(), 408, "Request Timeout");
		applyConfiguredErrorPage(response, findServerConfig(client->getServerPort()));
		client->setResponse(response.toString());
		client->setShouldClose(true);
		_pollFds[pollIndex].events |= POLLOUT;
	}

	checkCgiTasks(now);
}
