#pragma once

#include <string>
#include <vector>
#include <map>
#include <cstddef>

struct LocationConfig
{
    std::string path;
    std::vector<std::string> allowedMethods;
    bool autoindex;
    std::string uploadPath;
    std::string root;
    std::string index;
    std::size_t maxBodySize;
    bool hasMaxBodySize;
    std::map<std::string, std::string> cgiInterpreters;

    LocationConfig()
        : autoindex(false), maxBodySize(0), hasMaxBodySize(false)
    {
    }
};
