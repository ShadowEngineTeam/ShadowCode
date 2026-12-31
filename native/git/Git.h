#pragma once

#include "GitCommands.h"

#include <cstdio>
#include <git2.h>
#include <memory>
#include <set>

/**
 * Ends a command with what git would say.
 */
struct Failure
{
	int code;
	std::string message;
};

template <typename T, void (*Free)(T *)>
struct Freer
{
	void operator()(T *value) const { Free(value); }
};
template <typename T, void (*Free)(T *)>
using Owned = std::unique_ptr<T, Freer<T, Free>>;

using Repository = Owned<git_repository, git_repository_free>;
using Object = Owned<git_object, git_object_free>;
using Commit = Owned<git_commit, git_commit_free>;
using Tree = Owned<git_tree, git_tree_free>;
using Tag = Owned<git_tag, git_tag_free>;
using Blob = Owned<git_blob, git_blob_free>;
using Reference = Owned<git_reference, git_reference_free>;
using Index = Owned<git_index, git_index_free>;
using Diff = Owned<git_diff, git_diff_free>;
using Patch = Owned<git_patch, git_patch_free>;
using Config = Owned<git_config, git_config_free>;
using Remote = Owned<git_remote, git_remote_free>;
using Signature = Owned<git_signature, git_signature_free>;
using Annotated = Owned<git_annotated_commit, git_annotated_commit_free>;
using Rebase = Owned<git_rebase, git_rebase_free>;
using Walk = Owned<git_revwalk, git_revwalk_free>;
using Reflog = Owned<git_reflog, git_reflog_free>;
using StatusList = Owned<git_status_list, git_status_list_free>;
using Blame = Owned<git_blame, git_blame_free>;

struct Buffer
{
	git_buf value = GIT_BUF_INIT;
	~Buffer() { git_buf_dispose(&value); }
	std::string text() const { return std::string(value.ptr ? value.ptr : "", value.size); }
};

/**
 * Texts for libgit2.
 */
struct Strings
{
	std::vector<std::string> texts;
	std::vector<char *> pointers;
	git_strarray array;

	explicit Strings(std::vector<std::string> from) : texts(std::move(from))
	{
		for (std::string &text : texts)
			pointers.push_back(&text[0]);
		array = {pointers.data(), pointers.size()};
	}
	Strings(const Strings &) = delete;
};

/**
 * Settings like -q and --format=x, then the rest. What comes after -- are always paths.
 */
struct Options
{
	std::map<std::string, std::string> values;
	std::vector<std::string> rest;
	std::vector<std::string> paths;
	bool hasPaths = false;

	/**
	 * @param withValue The ones where the next argument belongs to it.
	 */
	Options(const std::vector<std::string> &args, const std::set<std::string> &withValue = {});

	bool has(const std::string &name) const { return values.count(name) > 0; }
	std::string get(const std::string &name, const std::string &other = "") const
	{
		auto found = values.find(name);

		return found == values.end() ? other : found->second;
	}
};

struct Git
{
	const GitCommand &command;
	Repository repository;
	std::string output;
	std::string errors;
	int code = 0;

	explicit Git(const GitCommand &command) : command(command) {}

	void run();
	void open();

	/**
	 * Fails with the message of libgit2.
	 */
	void check(int result);

	// Reading
	void revParse(const Options &options);
	void config(const Options &options);
	void status(const Options &options);
	void log(const Options &options, bool isShow);
	void show(const Options &options);
	void diff(const Options &options, bool isTree);
	void catFile(const Options &options);
	void listTree(const Options &options);
	void listFiles(const Options &options);
	void mergeBase(const Options &options);
	void forEachRef(const Options &options);
	void revList(const Options &options);
	void symbolicRef(const Options &options);
	void blame(const Options &options);
	void reflog(const Options &options);

	// Changing
	void init(const Options &options);
	void add(const Options &options);
	void remove(const Options &options);
	void move(const Options &options);
	void clean(const Options &options);
	void hashObject(const Options &options);
	void updateIndex(const Options &options);
	void updateRef(const Options &options);
	void reset(const Options &options);
	void restore(const Options &options);
	void checkout(const Options &options);
	void commit(const Options &options);
	void branch(const Options &options);
	void tag(const Options &options);
	void merge(const Options &options);
	void cherryPick(const Options &options);
	void rebase(const Options &options);
	void stash(const Options &options);
	void apply(const Options &options);
	void mergeFile(const Options &options);

	// Others
	void remote(const Options &options);
	void fetch(const Options &options);
	void push(const Options &options);
	void pull(const Options &options);
	void clone(const Options &options);
	void listRemote(const Options &options);

	// Shared
	Object parse(const std::string &name);
	Commit parseCommit(const std::string &name);
	Commit toCommit(const Object &object, const std::string &name);
	Tree treeOf(const std::string &name);
	Commit head();
	Index index();
	std::string shortId(const git_oid &id);
	std::string shortBranch();
	std::string upstreamOf(const std::string &branch);
	Signature signature(const char *kind);
	void stage(const std::vector<std::string> &paths, bool isOnlyKnown);
	void takeFromTree(git_tree *tree, const std::vector<std::string> &paths, bool toIndex, bool toFiles);
	void checkoutTree(const Object &target, bool isForced, const char *action);
	bool reportConflicts(git_index *index, const std::string &ending);
	git_oid createCommit(const std::string &message, const std::vector<const git_commit *> &parents, git_tree *tree, const git_signature *author);
	void mergeInto(const git_annotated_commit *other, const std::string &name, const std::string &message);
	void rebaseOnto(const git_annotated_commit *upstream, const git_annotated_commit *onto);
	void continueRebase(git_rebase *rebase, bool isStopped);
	Diff createDiff(const Options &options, bool isTree);
	void printDiff(git_diff *diff, const Options &options);
	void findRenames(git_diff *diff, const Options &options);
	bool matches(const std::string &path, const std::vector<std::string> &patterns);
	std::string relative(const std::string &path);
	std::vector<std::string> relative(const std::vector<std::string> &paths);
	void download(git_remote *remote, const std::vector<std::string> &refs, const Options &options);
	git_remote_callbacks callbacks();
	std::string setting(const std::string &name);

	bool wasAsked = false;
	std::string rejected;
};

std::string toText(const git_oid &id);

/**
 * Windows needs other functions for letters like ş in paths.
 */
FILE *openFile(const std::string &path, const char *mode);
bool deleteFile(const std::string &path);
bool renameFile(const std::string &from, const std::string &to);
