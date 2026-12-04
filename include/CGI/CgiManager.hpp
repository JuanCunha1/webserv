#pragma once

#include <vector>
#include <cstddef>

#include "CGI/CgiHandler.hpp"

class CgiTask
{
private:
	int _clientFd;
	CgiHandler *_handler;

	CgiTask();
	CgiTask(const CgiTask &other);
	CgiTask &operator=(const CgiTask &other);

public:
	CgiTask(int clientFd, CgiHandler *handler);

	int getClientFd() const;
	CgiHandler *getHandler() const;
	bool usesFd(int fd) const;
};

class CgiManager
{
private:
	std::vector<CgiTask *> _tasks;

	CgiManager(const CgiManager &other);
	CgiManager &operator=(const CgiManager &other);

public:
	CgiManager();
	~CgiManager();

	bool add(int clientFd, CgiHandler *handler);
	CgiTask *findCgiByClient(int clientFd) const;
	CgiTask *findCgiByFd(int pipeFd) const;
	bool remove(CgiTask *task);
	bool removeCgiByClient(int clientFd);

	size_t size() const;
	CgiTask *at(size_t index) const;
};
