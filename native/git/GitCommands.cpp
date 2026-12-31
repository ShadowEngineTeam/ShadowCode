#include "Git.h"
#include "GitHttp.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <mutex>

using std::string;
using std::vector;

#ifdef _WIN32
#include <windows.h>

static std::wstring widen(const string &text)
{
	std::wstring wide(static_cast<size_t>(MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0)), L'\0');
	MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), &wide[0], static_cast<int>(wide.size()));

	return wide;
}

FILE *openFile(const string &path, const char *mode) { return _wfopen(widen(path).c_str(), widen(mode).c_str()); }

bool deleteFile(const string &path) { return _wremove(widen(path).c_str()) == 0 || RemoveDirectoryW(widen(path).c_str()); }

bool renameFile(const string &from, const string &to) { return _wrename(widen(from).c_str(), widen(to).c_str()) == 0; }

/**
 * Git only uses / in paths.
 */
static string clean(string path)
{
	if (path.size() > 2 && path[1] == ':' && path[2] == '\\')
		std::replace(path.begin(), path.end(), '\\', '/');

	return path;
}
#else
FILE *openFile(const string &path, const char *mode) { return fopen(path.c_str(), mode); }

bool deleteFile(const string &path) { return std::remove(path.c_str()) == 0; }

bool renameFile(const string &from, const string &to) { return rename(from.c_str(), to.c_str()) == 0; }

static string clean(string path) { return path; }
#endif

std::string toText(const git_oid &id)
{
	char text[GIT_OID_SHA1_HEXSIZE + 1];

	return git_oid_tostr(text, sizeof(text), &id);
}

Options::Options(const vector<string> &args, const std::set<string> &withValue)
{
	for (size_t i = 0; i < args.size(); i++)
	{
		const string &arg = args[i];
		const size_t equals = arg.find('=');
		if (hasPaths)
			paths.push_back(arg);
		else if (arg == "--")
			hasPaths = true;
		else if (arg.size() < 2 || arg[0] != '-')
			rest.push_back(arg);
		else if (withValue.count(arg) && i + 1 < args.size())
			values[arg] = args[++i];
		else if (arg.compare(0, 2, "--") == 0 && equals != string::npos)
			values[arg.substr(0, equals)] = arg.substr(equals + 1);
		else if (arg[1] == 'n' && arg.size() > 2)
			values["-n"] = arg.substr(2);
		else
			values[arg];
	}
}

void Git::check(int result)
{
	if (result >= 0)
		return;

	const git_error *error = git_error_last();
	const string problem = takeHttpProblem(), message = error && error->message ? error->message : "unknown error";
	if (!problem.empty())
		throw Failure{128, problem};
	if (result == GIT_ELOCKED)
		throw Failure{128, "fatal: Unable to lock: " + message + "\n\nAnother git process seems to be running in this repository."};
	if (error && error->klass == GIT_ERROR_NET)
		throw Failure{128, "fatal: Could not read from remote repository. " + message};

	throw Failure{128, "fatal: " + message};
}

void Git::open()
{
	git_repository *raw = nullptr;
	const int result = git_repository_open_ext(&raw, command.folder.c_str(), 0, nullptr);
	if (result == GIT_ENOTFOUND)
		throw Failure{128, "fatal: not a git repository (or any of the parent directories): .git"};
	check(result);
	repository.reset(raw);
}

void Git::run()
{
	vector<string> args = command.args;
	// Settings for one command, none of the ones that are used change anything here
	while (args.size() > 1 && args[0] == "-c")
		args.erase(args.begin(), args.begin() + 2);
	if (args.empty())
		throw Failure{1, "usage: git <command>"};

	const string name = args[0];
	args.erase(args.begin());
	if (name == "--version" || name == "version")
	{
		int major, minor, revision;
		git_libgit2_version(&major, &minor, &revision);
		// The one that these commands behave like
		output = "git version 2.43.0 (libgit2 " + std::to_string(major) + "." + std::to_string(minor) + "." + std::to_string(revision) + ")\n";
		return;
	}
	if (name == "init")
		return init(Options(args, {"-b"}));
	if (name == "clone")
		return clone(Options(args, {"--branch", "-b"}));
	if (name == "merge-file")
		return mergeFile(Options(args));
	if (name == "check-ref-format")
	{
		int isValid = 0;
		const string branch = args.empty() ? "" : args.back();
		git_branch_name_is_valid(&isValid, branch.c_str());
		if (!isValid)
			throw Failure{128, "fatal: '" + branch + "' is not a valid branch name"};
		output = branch + "\n";
		return;
	}

	if (name == "config")
	{
		try
		{
			open();
		}
		catch (const Failure &)
		{
			// The ones of the user also work outside of a repository
		}
		return config(Options(args));
	}

	open();
	if (name == "rev-parse")
		return revParse(Options(args));
	if (name == "status")
		return status(Options(args));
	if (name == "log" || name == "show")
	{
		const Options options(args, {"-n"});
		return name == "log" ? log(options, false) : show(options);
	}
	if (name == "diff" || name == "diff-tree")
		return diff(Options(args), name == "diff-tree");
	if (name == "cat-file")
		return catFile(Options(args));
	if (name == "ls-tree")
		return listTree(Options(args));
	if (name == "ls-files")
		return listFiles(Options(args));
	if (name == "merge-base")
		return mergeBase(Options(args));
	if (name == "for-each-ref")
		return forEachRef(Options(args, {"--format", "--sort", "--contains", "--count"}));
	if (name == "rev-list")
		return revList(Options(args));
	if (name == "symbolic-ref")
		return symbolicRef(Options(args));
	if (name == "blame")
		return blame(Options(args));
	if (name == "reflog")
		return reflog(Options(args));

	if (name == "add")
		return add(Options(args));
	if (name == "rm")
		return remove(Options(args));
	if (name == "mv")
		return move(Options(args));
	if (name == "clean")
		return clean(Options(args));
	if (name == "hash-object")
		return hashObject(Options(args, {"--path"}));
	if (name == "update-index")
		return updateIndex(Options(args));
	if (name == "update-ref")
		return updateRef(Options(args));
	if (name == "reset")
		return reset(Options(args));
	if (name == "restore")
		return restore(Options(args, {"--source"}));
	if (name == "checkout")
		return checkout(Options(args));
	if (name == "commit")
		return commit(Options(args, {"--file", "-m"}));
	if (name == "branch")
		return branch(Options(args));
	if (name == "tag")
		return tag(Options(args, {"-m"}));
	if (name == "merge")
		return merge(Options(args));
	if (name == "cherry-pick")
		return cherryPick(Options(args));
	if (name == "rebase")
		return rebase(Options(args, {"--onto"}));
	if (name == "stash")
		return stash(Options(args, {"-m"}));
	if (name == "apply")
		return apply(Options(args));
	if (name == "remote")
		return remote(Options(args));
	if (name == "fetch")
		return fetch(Options(args));
	if (name == "push")
		return push(Options(args));
	if (name == "pull")
		return pull(Options(args));
	if (name == "ls-remote")
		return listRemote(Options(args));

	throw Failure{1, "git " + name + " isn't available on phones"};
}

GitResult runGit(const GitCommand &command, const string &home)
{
	static std::once_flag wasStarted;
	std::call_once(wasStarted, [&]
	{
		git_libgit2_init();
		git_libgit2_opts(GIT_OPT_SET_SEARCH_PATH, GIT_CONFIG_LEVEL_GLOBAL, clean(home).c_str());
		// Folders on the shared storage of Android belong to someone else. The editor already asks about trust.
		git_libgit2_opts(GIT_OPT_SET_OWNER_VALIDATION, 0);
	});

	Git git(command);
	setGitToken(command.token);
	try
	{
		git.run();
	}
	catch (const Failure &failure)
	{
		git.code = failure.code;
		git.errors += failure.message + "\n";
	}
	catch (const std::exception &exception)
	{
		git.code = 128;
		git.errors += string("fatal: ") + exception.what() + "\n";
	}

	return {git.code, std::move(git.output), std::move(git.errors)};
}

static vector<string> split(const char *texts)
{
	vector<string> all;
	for (const char *text = texts; *text != 0; text += strlen(text) + 1)
		all.push_back(text);

	return all;
}

int gitRun(const char *args, const char *folder, const char *environment, const char *input, int inputSize, const char *token, const char *home, char **output, int *outputSize, char **errors, int *errorsSize)
{
	GitCommand command;
	for (const string &arg : split(args))
		command.args.push_back(clean(arg));
	command.folder = clean(folder);
	command.input.assign(input, static_cast<size_t>(inputSize));
	command.token = token;
	for (const string &variable : split(environment))
		command.environment[variable.substr(0, variable.find('='))] = variable.substr(variable.find('=') + 1);
	const GitResult result = runGit(command, home);
	auto copy = [](const string &text, char **to, int *size)
	{
		*to = static_cast<char *>(malloc(text.size() + 1));
		memcpy(*to, text.data(), text.size());
		*size = static_cast<int>(text.size());
	};
	copy(result.output, output, outputSize);
	copy(result.errors, errors, errorsSize);

	return result.code;
}

string Git::setting(const string &name)
{
	git_config *raw = nullptr;
	check(git_repository_config_snapshot(&raw, repository.get()));
	Config config(raw);
	const char *value = nullptr;

	return git_config_get_string(&value, raw, name.c_str()) == 0 ? value : "";
}

Object Git::parse(const string &name)
{
	// The empty folder, git always knows it
	static const string EMPTY = "4b825dc642cb6eb9a060e54bf8d69288fbee4904";
	git_object *raw = nullptr;
	if (name == EMPTY)
	{
		git_treebuilder *builder = nullptr;
		git_oid id;
		check(git_treebuilder_new(&builder, repository.get(), nullptr));
		const int result = git_treebuilder_write(&id, builder);
		git_treebuilder_free(builder);
		check(result);
	}
	// What is staged: ":a.txt", or ":2:a.txt" while there is a conflict
	if (name[0] == ':')
	{
		const bool hasStage = name.compare(2, 1, ":") == 0;
		Index current = index();
		const git_index_entry *entry = git_index_get_bypath(current.get(), name.c_str() + (hasStage ? 3 : 1), hasStage ? name[1] - '0' : 0);
		if (entry == nullptr)
			throw Failure{128, "fatal: path '" + name.substr(hasStage ? 3 : 1) + "' does not exist in the index"};
		check(git_object_lookup(&raw, repository.get(), &entry->id, GIT_OBJECT_ANY));

		return Object(raw);
	}
	const int result = git_revparse_single(&raw, repository.get(), name.c_str());
	if (result != 0)
	{
		const size_t colon = name.find(':');
		if (colon != string::npos)
			throw Failure{128, "fatal: path '" + name.substr(colon + 1) + "' does not exist in '" + name.substr(0, colon) + "'"};
		throw Failure{128, "fatal: bad revision '" + name + "'"};
	}

	return Object(raw);
}

Commit Git::toCommit(const Object &object, const string &name)
{
	git_object *raw = nullptr;
	if (git_object_peel(&raw, object.get(), GIT_OBJECT_COMMIT) != 0)
		throw Failure{128, "fatal: bad revision '" + name + "'"};

	return Commit(reinterpret_cast<git_commit *>(raw));
}

Commit Git::parseCommit(const string &name)
{
	return toCommit(parse(name), name);
}

Tree Git::treeOf(const string &name)
{
	Object object = parse(name);
	git_object *raw = nullptr;
	check(git_object_peel(&raw, object.get(), GIT_OBJECT_TREE));

	return Tree(reinterpret_cast<git_tree *>(raw));
}

Commit Git::head()
{
	git_oid id;
	git_commit *raw = nullptr;
	if (git_reference_name_to_id(&id, repository.get(), "HEAD") != 0)
		return nullptr;
	check(git_commit_lookup(&raw, repository.get(), &id));

	return Commit(raw);
}

Index Git::index()
{
	git_index *raw = nullptr;
	check(git_repository_index(&raw, repository.get()));
	Index index(raw);
	check(git_index_read(raw, 0));

	return index;
}

string Git::shortId(const git_oid &id)
{
	git_object *raw = nullptr;
	if (git_object_lookup(&raw, repository.get(), &id, GIT_OBJECT_ANY) != 0)
		return toText(id).substr(0, 7);
	Object object(raw);
	Buffer text;
	check(git_object_short_id(&text.value, raw));

	return text.text();
}

string Git::shortBranch()
{
	git_reference *raw = nullptr;
	check(git_reference_lookup(&raw, repository.get(), "HEAD"));
	Reference head(raw);
	const char *target = git_reference_symbolic_target(raw);

	return target ? string(target).substr(string(target).find('/', 5) + 1) : "";
}

string Git::relative(const string &path)
{
	const string root = git_repository_workdir(repository.get()) ? git_repository_workdir(repository.get()) : "";
	string found = path;
	if (!root.empty() && (path + "/").compare(0, root.size(), root) == 0)
		found = path.size() < root.size() ? "" : path.substr(root.size());
	else if (path[0] != '/' && command.folder.size() > root.size() && command.folder.compare(0, root.size(), root) == 0)
		found = command.folder.substr(root.size()) + "/" + path;
	while (found.compare(0, 2, "./") == 0)
		found.erase(0, 2);
	while (!found.empty() && found.back() == '/')
		found.pop_back();

	return found == "." ? "" : found;
}

vector<string> Git::relative(const vector<string> &paths)
{
	vector<string> all;
	for (const string &path : paths)
	{
		all.push_back(relative(path));
		// All of them
		if (all.back().empty())
			return {};
	}

	return all;
}

bool Git::matches(const string &path, const vector<string> &wanted)
{
	if (wanted.empty())
		return true;
	for (const string &one : wanted)
		if (path == one || path.compare(0, one.size() + 1, one + "/") == 0)
			return true;

	return false;
}
