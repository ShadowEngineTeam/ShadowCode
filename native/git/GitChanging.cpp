#include "Git.h"

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <ctime>

using std::string;
using std::vector;

static string readFile(const string &path)
{
	string text;
	FILE *file = openFile(path, "rb");
	if (file == nullptr)
		throw Failure{128, "fatal: could not open '" + path + "'"};
	char buffer[65536];
	size_t length;
	while ((length = fread(buffer, 1, sizeof(buffer), file)) > 0)
		text.append(buffer, length);
	fclose(file);

	return text;
}

static bool exists(const string &path)
{
	FILE *file = openFile(path, "rb");
	if (file != nullptr)
		fclose(file);

	return file != nullptr;
}

Signature Git::signature(const char *kind)
{
	auto get = [&](const string &variable, const string &name)
	{
		auto found = command.environment.find(string("GIT_") + kind + "_" + variable);
		const string text = found == command.environment.end() ? "" : found->second;
		// What the editor says is only for when there's nothing else
		const string own = setting("user." + name);

		return own.empty() ? text : own;
	};
	const string name = get("NAME", "name"), email = get("EMAIL", "email");
	if (name.empty() || email.empty())
		throw Failure{128, "Author identity unknown\n\n*** Please tell me who you are.\n\nfatal: unable to auto-detect email address"};
	git_signature *raw = nullptr;
	auto date = command.environment.find(string("GIT_") + kind + "_DATE");
	long long time = 0;
	int zone = 0;
	if (date != command.environment.end() && sscanf(date->second.c_str(), "%lld %d", &time, &zone) == 2)
		check(git_signature_new(&raw, name.c_str(), email.c_str(), time, zone / 100 * 60 + zone % 100));
	else
		check(git_signature_now(&raw, name.c_str(), email.c_str()));

	return Signature(raw);
}

void Git::init(const Options &options)
{
	git_repository_init_options settings = GIT_REPOSITORY_INIT_OPTIONS_INIT;
	settings.flags = GIT_REPOSITORY_INIT_MKPATH;
	const string branch = options.get("-b", "main");
	settings.initial_head = branch.c_str();
	git_repository *raw = nullptr;
	const string folder = options.rest.empty() ? command.folder : options.rest[0];
	check(git_repository_init_ext(&raw, folder.c_str(), &settings));
	repository.reset(raw);
	output = "Initialized empty Git repository in " + string(git_repository_path(raw)) + "\n";
}

void Git::stage(const vector<string> &paths, bool isOnlyKnown)
{
	Index current = index();
	// What git add does with conflicts too
	Strings specs(paths);
	if (!isOnlyKnown)
		check(git_index_add_all(current.get(), &specs.array, GIT_INDEX_ADD_DISABLE_PATHSPEC_MATCH, nullptr, nullptr));
	check(git_index_update_all(current.get(), &specs.array, nullptr, nullptr));
	check(git_index_write(current.get()));
}

void Git::add(const Options &options)
{
	const vector<string> paths = relative(options.paths.empty() ? options.rest : options.paths);
	Index current = index();
	const string root = git_repository_workdir(repository.get());
	for (const string &path : paths)
	{
		size_t position;
		if (!exists(root + path) && git_index_find_prefix(&position, current.get(), path.c_str()) != 0 && git_index_get_bypath(current.get(), path.c_str(), 1) == nullptr)
			throw Failure{128, "fatal: pathspec '" + path + "' did not match any files"};
	}
	stage(paths, options.has("-u"));
}

void Git::remove(const Options &options)
{
	Index current = index();
	const vector<string> paths = relative(options.paths.empty() ? options.rest : options.paths);
	vector<string> found;
	for (size_t i = 0; i < git_index_entrycount(current.get()); i++)
	{
		const char *path = git_index_get_byindex(current.get(), i)->path;
		if (matches(path, paths) && (found.empty() || found.back() != path))
			found.push_back(path);
	}
	if (found.empty() && !paths.empty())
		throw Failure{128, "fatal: pathspec '" + paths[0] + "' did not match any files"};
	const string root = git_repository_workdir(repository.get());
	for (const string &path : found)
	{
		check(git_index_remove_bypath(current.get(), path.c_str()));
		if (!options.has("--cached"))
			deleteFile(root + path);
		if (!options.has("-q"))
			output += "rm '" + path + "'\n";
	}
	check(git_index_write(current.get()));
}

void Git::move(const Options &options)
{
	const string from = relative(options.rest.at(0)), to = relative(options.rest.at(1)), root = git_repository_workdir(repository.get());
	Index current = index();
	const git_index_entry *entry = git_index_get_bypath(current.get(), from.c_str(), 0);
	if (entry == nullptr)
		throw Failure{128, "fatal: not under version control, source=" + from + ", destination=" + to};
	if (!renameFile(root + from, root + to))
		throw Failure{128, "fatal: renaming '" + from + "' failed: " + strerror(errno)};
	git_index_entry moved = *entry;
	moved.path = to.c_str();
	check(git_index_add(current.get(), &moved));
	check(git_index_remove(current.get(), from.c_str(), 0));
	check(git_index_write(current.get()));
}

void Git::clean(const Options &options)
{
	git_status_options settings = GIT_STATUS_OPTIONS_INIT;
	settings.show = GIT_STATUS_SHOW_WORKDIR_ONLY;
	settings.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS;
	git_status_list *raw = nullptr;
	check(git_status_list_new(&raw, repository.get(), &settings));
	StatusList list(raw);
	const string root = git_repository_workdir(repository.get());
	const vector<string> paths = relative(options.paths);
	for (size_t i = 0; i < git_status_list_entrycount(raw); i++)
	{
		const git_status_entry *entry = git_status_byindex(raw, i);
		if (entry->status != GIT_STATUS_WT_NEW || !matches(entry->index_to_workdir->new_file.path, paths))
			continue;
		string path = entry->index_to_workdir->new_file.path;
		deleteFile(root + path);
		// Git has no empty folders
		for (size_t end = path.rfind('/'); end != string::npos; end = path.rfind('/'))
		{
			path.resize(end);
			if (!deleteFile(root + path))
				break;
		}
	}
}

void Git::hashObject(const Options &options)
{
	git_oid id;
	string data = command.input;
	Buffer filtered;
	if (options.has("--path"))
	{
		// Line ends and such depend on the path
		git_filter_list *filters = nullptr;
		check(git_filter_list_load(&filters, repository.get(), nullptr, relative(options.get("--path")).c_str(), GIT_FILTER_TO_ODB, GIT_FILTER_DEFAULT));
		const int result = git_filter_list_apply_to_buffer(&filtered.value, filters, data.data(), data.size());
		git_filter_list_free(filters);
		check(result);
		data = filtered.text();
	}
	check(git_blob_create_from_buffer(&id, repository.get(), data.data(), data.size()));
	output = toText(id) + "\n";
}

void Git::updateIndex(const Options &options)
{
	// mode, id and path, or all of them with commas
	vector<string> parts = options.rest;
	git_index_entry entry = {};
	entry.mode = static_cast<uint32_t>(strtoul(parts.at(0).c_str(), nullptr, 8));
	check(git_oid_fromstr(&entry.id, parts.at(1).c_str()));
	const string path = relative(parts.at(2));
	entry.path = path.c_str();
	Index current = index();
	if (!options.has("--add") && git_index_get_bypath(current.get(), path.c_str(), 0) == nullptr)
		throw Failure{128, "error: " + path + ": cannot add to the index - missing --add option?"};
	git_index_conflict_remove(current.get(), path.c_str());
	check(git_index_add(current.get(), &entry));
	check(git_index_write(current.get()));
}

void Git::updateRef(const Options &options)
{
	const string name = options.rest.at(0);
	if (options.has("-d"))
	{
		const string target = name == "HEAD" ? "refs/heads/" + shortBranch() : name;

		return check(git_reference_remove(repository.get(), target.c_str()));
	}
	git_oid id, old;
	check(git_oid_fromstr(&id, toText(*git_object_id(parse(options.rest.at(1)).get())).c_str()));
	git_reference *raw = nullptr;
	int result;
	if (options.rest.size() > 2 && options.rest[2].find_first_not_of('0') != string::npos)
	{
		check(git_oid_fromstr(&old, options.rest[2].c_str()));
		result = git_reference_create_matching(&raw, repository.get(), name.c_str(), &id, 1, &old, nullptr);
	}
	else
		result = git_reference_create(&raw, repository.get(), name.c_str(), &id, options.rest.size() < 3, nullptr);
	Reference reference(raw);
	if (result == GIT_EMODIFIED || result == GIT_EEXISTS)
		throw Failure{128, "fatal: update_ref failed for ref '" + name + "': cannot lock ref '" + name + "'"};
	check(result);
}

/**
 * Fills the index and the files from a tree, or files from the index without one.
 */
void Git::takeFromTree(git_tree *tree, const vector<string> &paths, bool toIndex, bool toFiles)
{
	Index current = index();
	if (toIndex)
	{
		git_index *raw = nullptr;
		check(git_index_new(&raw));
		Index other(raw);
		if (tree)
			check(git_index_read_tree(raw, tree));
		vector<string> gone;
		for (size_t i = 0; i < git_index_entrycount(current.get()); i++)
		{
			const git_index_entry *entry = git_index_get_byindex(current.get(), i);
			if (matches(entry->path, paths) && (git_index_entry_stage(entry) != 0 || git_index_get_bypath(raw, entry->path, 0) == nullptr) && (gone.empty() || gone.back() != entry->path))
				gone.push_back(entry->path);
		}
		for (const string &path : gone)
			check(git_index_remove_bypath(current.get(), path.c_str()));
		for (size_t i = 0; i < git_index_entrycount(raw); i++)
		{
			const git_index_entry *entry = git_index_get_byindex(raw, i), *old = git_index_get_bypath(current.get(), entry->path, 0);
			if (matches(entry->path, paths) && (old == nullptr || !git_oid_equal(&old->id, &entry->id) || old->mode != entry->mode))
				check(git_index_add(current.get(), entry));
		}
		check(git_index_write(current.get()));
	}
	if (!toFiles)
		return;

	bool isKnown = paths.empty();
	for (size_t i = 0; i < git_index_entrycount(current.get()) && !isKnown; i++)
		isKnown = matches(git_index_get_byindex(current.get(), i)->path, paths);
	if (!isKnown)
		throw Failure{1, "error: pathspec '" + paths[0] + "' did not match any file(s) known to git."};
	git_checkout_options settings = GIT_CHECKOUT_OPTIONS_INIT;
	settings.checkout_strategy = GIT_CHECKOUT_FORCE | GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH | GIT_CHECKOUT_DONT_UPDATE_INDEX;
	Strings specs(paths);
	settings.paths = specs.array;
	check(git_checkout_index(repository.get(), current.get(), &settings));
	// With the new times, or everything would have to be read again
	check(git_index_update_all(current.get(), &specs.array, nullptr, nullptr) == GIT_EUSER ? 0 : 0);
}

void Git::reset(const Options &options)
{
	const bool isMoving = options.has("--hard") || options.has("--soft") || options.has("--keep") || options.has("--mixed");
	if (options.hasPaths && !isMoving)
	{
		// Git can't do it without a commit, the extension uses rm then
		Tree tree = treeOf(options.rest.empty() ? "HEAD" : options.rest[0]);

		return takeFromTree(tree.get(), relative(options.paths), true, false);
	}

	Object target = parse(options.rest.empty() ? "HEAD" : options.rest[0]);
	Commit commit = toCommit(target, options.rest.empty() ? "HEAD" : options.rest[0]);
	if (options.has("--keep"))
	{
		checkoutTree(Object(reinterpret_cast<git_object *>(commit.release())), false, "reset");
		commit = parseCommit(options.rest.at(0));
	}
	git_checkout_options settings = GIT_CHECKOUT_OPTIONS_INIT;
	settings.checkout_strategy = GIT_CHECKOUT_FORCE;
	const git_reset_t kind = options.has("--hard") ? GIT_RESET_HARD : options.has("--soft") || options.has("--keep") ? GIT_RESET_SOFT : GIT_RESET_MIXED;
	check(git_reset(repository.get(), reinterpret_cast<git_object *>(commit.get()), kind, &settings));
	if (kind != GIT_RESET_SOFT)
		check(git_repository_state_cleanup(repository.get()));
}

void Git::restore(const Options &options)
{
	const vector<string> paths = relative(options.paths);
	const bool isStaged = options.has("--staged"), isFiles = options.has("--worktree") || !isStaged;
	Tree tree;
	if (isStaged || options.has("--source"))
		tree = treeOf(options.get("--source", "HEAD"));
	if (tree && !isStaged)
	{
		git_checkout_options settings = GIT_CHECKOUT_OPTIONS_INIT;
		settings.checkout_strategy = GIT_CHECKOUT_FORCE | GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH | GIT_CHECKOUT_DONT_UPDATE_INDEX;
		Strings specs(paths);
		settings.paths = specs.array;

		return check(git_checkout_tree(repository.get(), reinterpret_cast<git_object *>(tree.get()), &settings));
	}
	takeFromTree(tree.get(), paths, isStaged, isFiles);
}

/**
 * Keeps what isn't committed, or fails when it's in the way.
 */
void Git::checkoutTree(const Object &target, bool isForced, const char *action)
{
	vector<string> blocked;
	git_checkout_options settings = GIT_CHECKOUT_OPTIONS_INIT;
	settings.checkout_strategy = isForced ? GIT_CHECKOUT_FORCE : GIT_CHECKOUT_SAFE;
	settings.notify_flags = GIT_CHECKOUT_NOTIFY_CONFLICT;
	settings.notify_payload = &blocked;
	settings.notify_cb = [](git_checkout_notify_t, const char *path, const git_diff_file *, const git_diff_file *, const git_diff_file *, void *to)
	{
		static_cast<vector<string> *>(to)->push_back(path);
		return 0;
	};
	const int result = git_checkout_tree(repository.get(), target.get(), &settings);
	if (result != GIT_ECONFLICT)
		return check(result);

	string text = string("error: Your local changes to the following files would be overwritten by ") + action + ":\n";
	for (const string &path : blocked)
		text += "\t" + path + "\n";
	throw Failure{1, text + "Please commit your changes or stash them before you " + (action == string("checkout") ? "switch branches" : "merge") + ".\nAborting"};
}

void Git::checkout(const Options &options)
{
	if (options.hasPaths && !options.has("-b"))
	{
		Tree tree = options.rest.empty() ? nullptr : treeOf(options.rest[0]);

		return takeFromTree(tree.get(), relative(options.paths), tree != nullptr, true);
	}

	string name = options.rest.empty() ? "HEAD" : options.rest[0], start = name;
	const bool isNew = options.has("-b");
	if (isNew)
		start = options.rest.size() > 1 ? options.rest[1] : "HEAD";
	git_reference *raw = nullptr;
	bool isBranch = !isNew && !options.has("--track") && git_branch_lookup(&raw, repository.get(), name.c_str(), GIT_BRANCH_LOCAL) == 0;
	Reference reference(raw);
	string upstream;
	// origin/name makes a branch that follows it, like only the name when a remote has it
	if (options.has("--track") || (!isBranch && !isNew && !options.has("--detach")))
	{
		git_strarray remotes;
		check(git_remote_list(&remotes, repository.get()));
		for (size_t i = 0; i < remotes.count && upstream.empty(); i++)
		{
			const string start = string(remotes.strings[i]) + "/", full = options.has("--track") ? name : start + name;
			git_reference *found = nullptr;
			if (full.compare(0, start.size(), start) == 0 && git_branch_lookup(&found, repository.get(), full.c_str(), GIT_BRANCH_REMOTE) == 0)
			{
				git_reference_free(found);
				upstream = full;
				name = full.substr(start.size());
			}
		}
		git_strarray_dispose(&remotes);
		start = upstream.empty() ? start : upstream;
	}

	if (isNew && git_repository_head_unborn(repository.get()) == 1)
		return check(git_repository_set_head(repository.get(), ("refs/heads/" + name).c_str()));
	git_object *found = nullptr;
	if (git_revparse_single(&found, repository.get(), isBranch ? ("refs/heads/" + name).c_str() : start.c_str()) != 0)
		throw Failure{1, "error: pathspec '" + start + "' did not match any file(s) known to git."};
	Object object(found);
	Commit commit = toCommit(object, start);
	const git_oid id = *git_commit_id(commit.get());
	if (isNew || !upstream.empty())
	{
		git_reference *made = nullptr;
		if (git_branch_create(&made, repository.get(), name.c_str(), commit.get(), 0) != 0)
			throw Failure{128, "fatal: A branch named '" + name + "' already exists."};
		reference.reset(made);
		isBranch = true;
		if (!upstream.empty())
			check(git_branch_set_upstream(made, upstream.c_str()));
	}

	try
	{
		checkoutTree(Object(reinterpret_cast<git_object *>(commit.release())), options.has("-f"), "checkout");
	}
	catch (const Failure &)
	{
		if (isNew || !upstream.empty())
			git_branch_delete(reference.get());
		throw;
	}
	if (isBranch)
		check(git_repository_set_head(repository.get(), git_reference_name(reference.get())));
	else
		check(git_repository_set_head_detached(repository.get(), &id));
}

git_oid Git::createCommit(const string &message, const vector<const git_commit *> &parents, git_tree *tree, const git_signature *author)
{
	Signature committer = signature("COMMITTER");
	git_oid id;
	vector<const git_commit *> all = parents;
	check(git_commit_create(&id, repository.get(), "HEAD", author, committer.get(), nullptr, message.c_str(), tree, all.size(), all.data()));

	return id;
}

void Git::commit(const Options &options)
{
	if (options.has("--all"))
		stage({}, true);
	Index current = index();
	if (git_index_has_conflicts(current.get()))
		throw Failure{128, "error: Committing is not possible because you have unmerged files.\nfatal: Exiting because of an unresolved conflict."};

	Commit last = head();
	const bool isAmending = options.has("--amend");
	string message;
	const string folder = git_repository_path(repository.get());
	if (options.has("--file"))
		message = options.get("--file") == "-" ? command.input : readFile(options.get("--file"));
	else if (options.has("-m"))
		message = options.get("-m");
	else if (isAmending && last)
		message = git_commit_message(last.get());
	else if (exists(folder + "MERGE_MSG"))
		message = readFile(folder + "MERGE_MSG");
	Buffer clean;
	// Files that git would have opened in an editor have hints in them
	check(git_message_prettify(&clean.value, message.c_str(), !options.has("--file") && !options.has("-m"), '#'));
	message = clean.text();
	if (options.has("--signoff"))
	{
		Signature by = signature("COMMITTER");
		const string line = "Signed-off-by: " + string(by->name) + " <" + by->email + ">";
		if (message.find(line) == string::npos)
			message += "\n" + line + "\n";
	}
	if (message.empty() && !options.has("--allow-empty-message"))
		throw Failure{1, "Aborting commit due to empty commit message."};

	git_oid id;
	git_tree *raw = nullptr;
	check(git_index_write_tree(&id, current.get()));
	check(git_tree_lookup(&raw, repository.get(), &id));
	Tree tree(raw);

	if (isAmending)
	{
		if (!last)
			throw Failure{128, "fatal: You have nothing to amend."};
		Signature committer = signature("COMMITTER");

		return check(git_commit_amend(&id, last.get(), "HEAD", nullptr, committer.get(), nullptr, message.c_str(), raw));
	}

	vector<Commit> merged;
	vector<const git_commit *> parents;
	if (last)
		parents.push_back(last.get());
	vector<git_oid> heads;
	git_repository_mergehead_foreach(repository.get(), [](const git_oid *found, void *to)
	{
		static_cast<vector<git_oid> *>(to)->push_back(*found);
		return 0;
	}, &heads);
	for (const git_oid &head : heads)
	{
		merged.push_back(parseCommit(toText(head)));
		parents.push_back(merged.back().get());
	}
	const bool isSame = last ? git_oid_equal(git_commit_tree_id(last.get()), &id) : git_index_entrycount(current.get()) == 0;
	if (isSame && heads.empty() && !options.has("--allow-empty"))
	{
		output = "nothing to commit, working tree clean\n";
		code = 1;
		return;
	}

	Signature author = signature("AUTHOR");
	// Like git, the one of a commit that is picked stays the author
	if (git_repository_state(repository.get()) == GIT_REPOSITORY_STATE_CHERRYPICK && exists(folder + "CHERRY_PICK_HEAD"))
	{
		git_signature *copy = nullptr;
		check(git_signature_dup(&copy, git_commit_author(parseCommit("CHERRY_PICK_HEAD").get())));
		author.reset(copy);
	}
	createCommit(message, parents, raw, author.get());
	const int state = git_repository_state(repository.get());
	if (state != GIT_REPOSITORY_STATE_REBASE_MERGE && state != GIT_REPOSITORY_STATE_REBASE_INTERACTIVE && state != GIT_REPOSITORY_STATE_REBASE)
		check(git_repository_state_cleanup(repository.get()));
}

void Git::branch(const Options &options)
{
	auto find = [&](const string &name)
	{
		git_reference *raw = nullptr;
		if (git_branch_lookup(&raw, repository.get(), name.c_str(), GIT_BRANCH_LOCAL) != 0)
			throw Failure{1, "error: branch '" + name + "' not found."};

		return Reference(raw);
	};
	const string current = git_repository_head_detached(repository.get()) == 1 ? "" : shortBranch();
	if (options.has("-d") || options.has("-D"))
	{
		const string name = options.rest.at(0);
		Reference reference = find(name);
		if (name == current)
			throw Failure{1, "error: cannot delete branch '" + name + "' used by worktree at '" + command.folder + "'"};
		if (options.has("-d"))
		{
			const string upstream = upstreamOf("refs/heads/" + name);
			Commit commit = parseCommit("refs/heads/" + name), into = parseCommit(upstream.empty() ? "HEAD" : upstream);
			if (!git_oid_equal(git_commit_id(commit.get()), git_commit_id(into.get())) && git_graph_descendant_of(repository.get(), git_commit_id(into.get()), git_commit_id(commit.get())) != 1)
				throw Failure{1, "error: the branch '" + name + "' is not fully merged"};
		}

		return check(git_branch_delete(reference.get()));
	}
	if (options.has("-m"))
	{
		const bool isOther = options.rest.size() > 1;
		git_reference *raw = nullptr;
		if (git_repository_head_unborn(repository.get()) == 1)
			return check(git_repository_set_head(repository.get(), ("refs/heads/" + options.rest.at(0)).c_str()));
		const int result = git_branch_move(&raw, find(isOther ? options.rest[0] : current).get(), options.rest.back().c_str(), 0);
		git_reference_free(raw);
		if (result == GIT_EEXISTS)
			throw Failure{128, "fatal: a branch named '" + options.rest.back() + "' already exists"};

		return check(result);
	}
	if (options.has("--set-upstream-to"))
	{
		const string upstream = options.rest.at(0);
		if (git_branch_set_upstream(find(options.rest.size() > 1 ? options.rest[1] : current).get(), upstream.c_str()) != 0)
			throw Failure{128, "fatal: the requested upstream branch '" + upstream + "' does not exist"};
		return;
	}
	if (options.rest.empty())
	{
		git_branch_iterator *all = nullptr;
		git_reference *raw = nullptr;
		git_branch_t kind;
		check(git_branch_iterator_new(&all, repository.get(), GIT_BRANCH_LOCAL));
		while (git_branch_next(&raw, &kind, all) == 0)
		{
			Reference reference(raw);
			const char *name = nullptr;
			git_branch_name(&name, raw);
			output += string(name == current ? "* " : "  ") + name + "\n";
		}
		git_branch_iterator_free(all);
		return;
	}

	git_reference *raw = nullptr;
	const int result = git_branch_create(&raw, repository.get(), options.rest[0].c_str(), parseCommit(options.rest.size() > 1 ? options.rest[1] : "HEAD").get(), 0);
	git_reference_free(raw);
	if (result == GIT_EEXISTS)
		throw Failure{128, "fatal: a branch named '" + options.rest[0] + "' already exists"};
	if (result == GIT_EINVALIDSPEC)
		throw Failure{128, "fatal: '" + options.rest[0] + "' is not a valid branch name"};
	check(result);
}

void Git::tag(const Options &options)
{
	// -a has the name after it, but everything that isn't a setting is in the same list
	const string name = options.rest.at(0);
	if (options.has("-d"))
	{
		if (git_tag_delete(repository.get(), name.c_str()) != 0)
			throw Failure{1, "error: tag '" + name + "' not found."};
		return;
	}
	Object target = parse(options.rest.size() > 1 ? options.rest[1] : "HEAD");
	git_oid id;
	int result;
	if (options.has("-m"))
	{
		Buffer message;
		check(git_message_prettify(&message.value, options.get("-m").c_str(), 0, '#'));
		result = git_tag_create(&id, repository.get(), name.c_str(), target.get(), signature("COMMITTER").get(), message.text().c_str(), 0);
	}
	else
		result = git_tag_create_lightweight(&id, repository.get(), name.c_str(), target.get(), 0);
	if (result == GIT_EEXISTS)
		throw Failure{128, "fatal: tag '" + name + "' already exists"};
	check(result);
}

bool Git::reportConflicts(git_index *index, const string &ending)
{
	if (!git_index_has_conflicts(index))
		return false;

	git_index_conflict_iterator *conflicts = nullptr;
	check(git_index_conflict_iterator_new(&conflicts, index));
	const git_index_entry *before, *ours, *theirs;
	while (git_index_conflict_next(&before, &ours, &theirs, conflicts) == 0)
	{
		const string path = (ours ? ours : theirs ? theirs : before)->path;
		output += (ours && theirs ? "CONFLICT (" + string(before ? "content" : "add/add") + "): Merge conflict in " + path : "CONFLICT (modify/delete): " + path + " was deleted on one side and changed on the other") + "\n";
	}
	git_index_conflict_iterator_free(conflicts);
	output += ending + "\n";
	code = 1;

	return true;
}

/**
 * @param theirs What the other side is called where both changed something.
 */
static git_checkout_options getSafe(const char *theirs = nullptr)
{
	git_checkout_options settings = GIT_CHECKOUT_OPTIONS_INIT;
	settings.checkout_strategy = GIT_CHECKOUT_SAFE | GIT_CHECKOUT_ALLOW_CONFLICTS | GIT_CHECKOUT_CONFLICT_STYLE_MERGE;
	settings.our_label = theirs ? "HEAD" : nullptr;
	settings.their_label = theirs;

	return settings;
}

void Git::mergeInto(const git_annotated_commit *other, const string &name, const string &message)
{
	git_merge_analysis_t analysis;
	git_merge_preference_t preference;
	const git_annotated_commit *others[] = {other};
	check(git_merge_analysis(&analysis, &preference, repository.get(), others, 1));
	if (analysis & GIT_MERGE_ANALYSIS_UP_TO_DATE)
	{
		output += "Already up to date.\n";
		return;
	}

	const git_oid *id = git_annotated_commit_id(other);
	if (analysis & GIT_MERGE_ANALYSIS_FASTFORWARD && !(preference & GIT_MERGE_PREFERENCE_NO_FASTFORWARD))
	{
		Commit commit = parseCommit(toText(*id));
		checkoutTree(Object(reinterpret_cast<git_object *>(commit.release())), false, "merge");
		if (git_repository_head_detached(repository.get()) == 1)
			return check(git_repository_set_head_detached(repository.get(), id));
		git_reference *raw = nullptr;
		check(git_reference_create(&raw, repository.get(), ("refs/heads/" + shortBranch()).c_str(), id, 1, ("merge " + name + ": Fast-forward").c_str()));
		git_reference_free(raw);
		output += "Fast-forward\n";
		return;
	}

	Index before = index();
	if (git_index_has_conflicts(before.get()))
		throw Failure{128, "error: Merging is not possible because you have unmerged files."};
	git_merge_options options = GIT_MERGE_OPTIONS_INIT;
	git_checkout_options settings = getSafe(name.c_str());
	const int result = git_merge(repository.get(), others, 1, &options, &settings);
	if (result == GIT_ECONFLICT)
		throw Failure{1, "error: Your local changes to the following files would be overwritten by merge\nPlease commit your changes or stash them before you merge.\nAborting"};
	check(result);
	FILE *file = openFile(string(git_repository_path(repository.get())) + "MERGE_MSG", "wb");
	if (file)
	{
		fwrite(message.data(), 1, message.size(), file);
		fclose(file);
	}
	Index merged = index();
	check(git_index_read(merged.get(), 1));
	if (!reportConflicts(merged.get(), "Automatic merge failed; fix conflicts and then commit the result."))
	{
		// Only empty when it is made without a message
		commit(Options({"-m", message, "--allow-empty"}, {"-m"}));
		output += "Merge made by the 'ort' strategy.\n";
	}
}

void Git::merge(const Options &options)
{
	if (options.has("--abort"))
	{
		if (git_repository_state(repository.get()) != GIT_REPOSITORY_STATE_MERGE)
			throw Failure{128, "fatal: There is no merge to abort (MERGE_HEAD missing)."};

		return reset(Options({"--hard", "HEAD"}));
	}
	const string name = options.rest.at(0);
	Commit commit = parseCommit(name);
	git_annotated_commit *raw = nullptr;
	check(git_annotated_commit_lookup(&raw, repository.get(), git_commit_id(commit.get())));
	Annotated other(raw);
	const string branch = git_repository_head_detached(repository.get()) == 1 ? "HEAD" : shortBranch();
	git_reference *found = nullptr;
	const bool isLocal = git_branch_lookup(&found, repository.get(), name.c_str(), GIT_BRANCH_LOCAL) == 0;
	git_reference_free(found);
	found = nullptr;
	const bool isRemote = !isLocal && git_branch_lookup(&found, repository.get(), name.c_str(), GIT_BRANCH_REMOTE) == 0;
	git_reference_free(found);
	mergeInto(other.get(), name, string("Merge ") + (isLocal ? "branch" : isRemote ? "remote-tracking branch" : "commit") + " '" + name + "'" + (branch == "main" || branch == "master" ? "" : " into " + branch) + "\n");
}

void Git::cherryPick(const Options &options)
{
	if (options.has("--abort"))
		return reset(Options({"--hard", "HEAD"}));

	Commit commit = parseCommit(options.rest.at(0));
	git_cherrypick_options settings = GIT_CHERRYPICK_OPTIONS_INIT;
	const string label = shortId(*git_commit_id(commit.get())) + " (" + git_commit_summary(commit.get()) + ")";
	settings.checkout_opts = getSafe(label.c_str());
	const int result = git_cherrypick(repository.get(), commit.get(), &settings);
	if (result == GIT_ECONFLICT)
		throw Failure{1, "error: Your local changes would be overwritten by cherry-pick.\nPlease commit your changes or stash them."};
	check(result);
	Index current = index();
	check(git_index_read(current.get(), 1));
	if (reportConflicts(current.get(), ""))
	{
		errors += "error: could not apply " + shortId(*git_commit_id(commit.get())) + "... " + git_commit_summary(commit.get()) + "\n";
		return;
	}
	this->commit(Options({"-m", git_commit_message(commit.get())}, {"-m"}));
	if (code != 0)
		throw Failure{1, "The previous cherry-pick is now empty, possibly due to conflict resolution."};
}

void Git::continueRebase(git_rebase *rebase, bool isStopped)
{
	Signature by = signature("COMMITTER");
	auto finish = [&]
	{
		git_oid id;
		Index current = index();
		check(git_index_read(current.get(), 1));
		if (reportConflicts(current.get(), "Resolve all conflicts manually, then continue."))
		{
			errors += "error: could not apply a commit\n";
			return false;
		}
		// Already there, so nothing is left of it
		const int result = git_rebase_commit(&id, rebase, nullptr, by.get(), nullptr, nullptr);
		check(result == GIT_EAPPLIED ? 0 : result);

		return true;
	};
	if (isStopped && !finish())
		return;
	git_rebase_operation *operation = nullptr;
	int result;
	while ((result = git_rebase_next(&operation, rebase)) == 0)
		if (!finish())
			return;
	check(result == GIT_ITEROVER ? 0 : result);
	check(git_rebase_finish(rebase, by.get()));
}

void Git::rebaseOnto(const git_annotated_commit *upstream, const git_annotated_commit *onto)
{
	git_status_options settings = GIT_STATUS_OPTIONS_INIT;
	settings.flags = GIT_STATUS_OPT_EXCLUDE_SUBMODULES;
	git_status_list *list = nullptr;
	check(git_status_list_new(&list, repository.get(), &settings));
	const bool isChanged = git_status_list_entrycount(list) > 0;
	git_status_list_free(list);
	if (isChanged)
		throw Failure{1, "error: cannot rebase: You have unstaged changes.\nerror: Please commit or stash them."};

	git_rebase_options options = GIT_REBASE_OPTIONS_INIT;
	options.checkout_options = getSafe();
	git_rebase *raw = nullptr;
	check(git_rebase_init(&raw, repository.get(), nullptr, upstream, onto, &options));
	Rebase rebase(raw);
	continueRebase(raw, false);
}

void Git::rebase(const Options &options)
{
	if (options.has("--abort") || options.has("--continue"))
	{
		git_rebase_options settings = GIT_REBASE_OPTIONS_INIT;
		settings.checkout_options = getSafe();
		git_rebase *raw = nullptr;
		if (git_rebase_open(&raw, repository.get(), &settings) != 0)
			throw Failure{128, "fatal: No rebase in progress?"};
		Rebase rebase(raw);
		if (options.has("--abort"))
			return check(git_rebase_abort(raw));

		return continueRebase(raw, true);
	}

	auto find = [&](const string &name)
	{
		git_annotated_commit *raw = nullptr;
		check(git_annotated_commit_lookup(&raw, repository.get(), git_commit_id(parseCommit(name).get())));

		return Annotated(raw);
	};
	Annotated upstream = find(options.rest.at(0)), onto = options.has("--onto") ? find(options.get("--onto")) : nullptr;
	rebaseOnto(upstream.get(), onto.get());
}

void Git::stash(const Options &options)
{
	const string action = options.rest.empty() ? "push" : options.rest[0];
	auto getIndex = [&]
	{
		const string name = options.rest.size() > 1 ? options.rest[1] : "stash@{0}";
		const size_t at = name.find('{');

		return static_cast<size_t>(atoi(name.c_str() + (at == string::npos ? 0 : at + 1)));
	};
	auto checkFound = [&](int result)
	{
		if (result == GIT_ENOTFOUND)
			throw Failure{1, "error: No stash found."};
		check(result);
	};

	if (action == "push")
	{
		if (options.has("-S"))
			throw Failure{1, "Stashing only what is staged isn't available on phones"};
		git_oid id;
		const string message = options.get("-m");
		const int result = git_stash_save(&id, repository.get(), signature("COMMITTER").get(), message.empty() ? nullptr : message.c_str(), options.has("-u") ? GIT_STASH_INCLUDE_UNTRACKED : GIT_STASH_DEFAULT);
		if (result == GIT_ENOTFOUND)
			// Git says it like that too, without failing
			output = "No local changes to save\n";
		else
			check(result);
		return;
	}
	if (action == "list")
	{
		git_reflog *raw = nullptr;
		git_reference *found = nullptr;
		if (git_reference_lookup(&found, repository.get(), "refs/stash") != 0)
			return;
		git_reference_free(found);
		check(git_reflog_read(&raw, repository.get(), "refs/stash"));
		Reflog log(raw);
		const string format = options.get("--format", "%gd: %gs");
		for (size_t i = 0; i < git_reflog_entrycount(raw); i++)
		{
			const git_reflog_entry *entry = git_reflog_entry_byindex(raw, i);
			Commit commit = parseCommit(toText(*git_reflog_entry_id_new(entry)));
			// The format always has the same parts, see STASH_FORMAT of the extension
			string text = format;
			auto put = [&](const string &name, const string &value)
			{
				for (size_t at = text.find(name); at != string::npos; at = text.find(name, at + value.size()))
					text.replace(at, name.size(), value);
			};
			string parents;
			for (unsigned j = 0; j < git_commit_parentcount(commit.get()); j++)
				parents += (j ? " " : "") + toText(*git_commit_parent_id(commit.get(), j));
			put("%n", "\n");
			put("%H", toText(*git_commit_id(commit.get())));
			put("%P", parents);
			put("%at", std::to_string(git_commit_author(commit.get())->when.time));
			put("%ct", std::to_string(git_commit_time(commit.get())));
			put("%gd", "stash@{" + std::to_string(i) + "}");
			put("%gs", git_reflog_entry_message(entry));
			output += text + (options.has("-z") ? '\0' : '\n');
		}
		return;
	}
	if (action == "show")
	{
		const string name = "stash@{" + std::to_string(getIndex()) + "}";
		git_object *raw = nullptr;
		if (git_revparse_single(&raw, repository.get(), name.c_str()) != 0)
			throw Failure{1, "error: No stash found."};
		git_object_free(raw);
		Options all = options;
		all.rest = {name + "^1", name};
		diff(all, false);
		git_object *untracked = nullptr;
		if (options.has("-u") && git_revparse_single(&untracked, repository.get(), (name + "^3").c_str()) == 0)
		{
			git_object_free(untracked);
			all.rest = {"4b825dc642cb6eb9a060e54bf8d69288fbee4904", name + "^3"};
			diff(all, false);
		}
		return;
	}
	if (action == "drop")
		return checkFound(git_stash_drop(repository.get(), getIndex()));
	if (action == "clear")
	{
		while (git_stash_drop(repository.get(), 0) == 0)
			;
		return;
	}

	git_stash_apply_options settings = GIT_STASH_APPLY_OPTIONS_INIT;
	settings.flags = options.has("--index") ? GIT_STASH_APPLY_REINSTATE_INDEX : GIT_STASH_APPLY_DEFAULT;
	settings.checkout_options = getSafe();
	const int result = git_stash_apply(repository.get(), getIndex(), &settings);
	if (result == GIT_ECONFLICT || result == GIT_EUNCOMMITTED)
		throw Failure{1, "error: Your local changes to the following files would be overwritten by merge\nPlease commit your changes or stash them before you merge.\nAborting"};
	checkFound(result);
	Index current = index();
	check(git_index_read(current.get(), 1));
	// It stays in the list then, like in git
	if (!reportConflicts(current.get(), "The stash entry is kept in case you need it again.") && action == "pop")
		check(git_stash_drop(repository.get(), getIndex()));
}

void Git::apply(const Options &options)
{
	string text = readFile(options.rest.at(0));
	if (options.has("--reverse"))
		throw Failure{1, "Applying a patch backwards isn't available on phones"};
	git_diff *raw = nullptr;
	check(git_diff_from_buffer(&raw, text.data(), text.size()));
	Diff diff(raw);
	git_apply_options settings = GIT_APPLY_OPTIONS_INIT;
	if (git_apply(repository.get(), raw, GIT_APPLY_LOCATION_WORKDIR, &settings) != 0)
		throw Failure{1, "error: patch does not apply"};
}

void Git::mergeFile(const Options &options)
{
	git_merge_file_input files[3];
	string texts[3];
	for (int i = 0; i < 3; i++)
	{
		texts[i] = readFile(options.rest.at(static_cast<size_t>(i)));
		git_merge_file_input_init(&files[i], GIT_MERGE_FILE_INPUT_VERSION);
		files[i].ptr = texts[i].data();
		files[i].size = texts[i].size();
		files[i].path = options.rest[static_cast<size_t>(i)].c_str();
	}
	git_merge_file_options settings = GIT_MERGE_FILE_OPTIONS_INIT;
	settings.our_label = files[0].path;
	settings.ancestor_label = files[1].path;
	settings.their_label = files[2].path;
	settings.flags = options.has("--diff3") ? GIT_MERGE_FILE_STYLE_DIFF3 : GIT_MERGE_FILE_STYLE_MERGE;
	git_merge_file_result merged = {};
	check(git_merge_file(&merged, &files[1], &files[0], &files[2], &settings));
	output.assign(merged.ptr, merged.len);
	code = merged.automergeable ? 0 : 1;
	git_merge_file_result_free(&merged);
}
