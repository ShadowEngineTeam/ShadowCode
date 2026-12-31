#include "Git.h"

#include <algorithm>
#include <climits>
#include <cstdlib>
#include <cstring>
#include <ctime>

using std::string;
using std::to_string;
using std::vector;

static const char END = '\0';

static bool startsWith(const string &text, const string &start)
{
	return text.compare(0, start.size(), start) == 0;
}

static vector<string> split(const string &text, char at)
{
	vector<string> parts(1);
	for (char letter : text)
		if (letter == at)
			parts.emplace_back();
		else
			parts.back() += letter;

	return parts;
}

void Git::revParse(const Options &options)
{
	if (options.has("--show-toplevel"))
	{
		const char *folder = git_repository_workdir(repository.get());
		if (folder == nullptr)
			throw Failure{128, "fatal: this operation must be run in a work tree"};
		string path = folder;
		if (path.size() > 1)
			path.pop_back();
		output += (options.get("--path-format") == "relative" ? "./" : path) + "\n";
	}
	// Relative to the folder when it can be, like git
	auto print = [&](string path)
	{
		if (!path.empty() && path.back() == '/')
			path.pop_back();
		output += (path == command.folder + "/.git" ? ".git" : path) + "\n";
	};
	if (options.has("--git-dir"))
		print(git_repository_path(repository.get()));
	if (options.has("--git-common-dir"))
		print(git_repository_commondir(repository.get()));
	for (const string &name : options.rest)
		output += toText(*git_object_id(parse(name).get())) + "\n";
}

void Git::config(const Options &options)
{
	Config all;
	git_config *raw = nullptr;
	if (repository)
		check(git_repository_config(&raw, repository.get()));
	else
		check(git_config_open_default(&raw));
	all.reset(raw);

	const bool isWriting = options.has("--add") || options.has("--unset") || options.has("--unset-all") || options.has("--replace-all") || (options.rest.size() > 1 && !options.has("--get") && !options.has("--get-all"));
	const bool isList = options.has("-l") || options.has("--list");
	const bool isGlobal = options.has("--global");
	const string name = options.rest.empty() ? "" : options.rest[0];
	if (isWriting || options.has("--local") || isGlobal || options.has("--system"))
	{
		git_config *level = nullptr;
		int found = isGlobal && isWriting ? git_config_open_global(&level, all.get()) : git_config_open_level(&level, all.get(), isGlobal ? GIT_CONFIG_LEVEL_GLOBAL : options.has("--system") ? GIT_CONFIG_LEVEL_SYSTEM : GIT_CONFIG_LEVEL_LOCAL);
		if (found != 0)
		{
			code = 1;
			return;
		}
		all.reset(level);
	}

	if (isWriting)
	{
		int result;
		if (options.has("--unset") || options.has("--unset-all"))
			result = git_config_delete_multivar(all.get(), name.c_str(), ".*");
		else if (options.has("--add"))
			// Matches none of the others
			result = git_config_set_multivar(all.get(), name.c_str(), "^$.", options.rest.at(1).c_str());
		else
			result = git_config_set_string(all.get(), name.c_str(), options.rest.at(1).c_str());
		if (result == GIT_ENOTFOUND)
			code = 5;
		else
			check(result);
		return;
	}

	if (isList)
	{
		check(git_config_foreach(all.get(), [](const git_config_entry *entry, void *to)
		{
			*static_cast<string *>(to) += string(entry->name) + "=" + (entry->value ? entry->value : "") + "\n";
			return 0;
		}, &output));
		return;
	}

	vector<string> values;
	git_config_get_multivar_foreach(all.get(), name.c_str(), nullptr, [](const git_config_entry *entry, void *to)
	{
		static_cast<vector<string> *>(to)->push_back(entry->value ? entry->value : "");
		return 0;
	}, &values);
	if (values.empty())
		code = 1;
	else if (options.has("--get-all"))
		for (const string &value : values)
			output += value + "\n";
	else
		output += values.back() + "\n";
}

void Git::status(const Options &options)
{
	git_status_options settings = GIT_STATUS_OPTIONS_INIT;
	settings.flags = GIT_STATUS_OPT_RENAMES_HEAD_TO_INDEX | GIT_STATUS_OPT_UPDATE_INDEX;
	if (!options.has("-uno"))
		settings.flags |= GIT_STATUS_OPT_INCLUDE_UNTRACKED | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS;
	if (options.has("--ignore-submodules"))
		settings.flags |= GIT_STATUS_OPT_EXCLUDE_SUBMODULES;
	if (options.has("--find-renames"))
		settings.rename_threshold = static_cast<uint16_t>(atoi(options.get("--find-renames").c_str()));

	git_status_list *raw = nullptr;
	check(git_status_list_new(&raw, repository.get(), &settings));
	StatusList list(raw);

	// Paths, so they are sorted like the ones of git
	std::map<string, string> tracked, untracked;
	for (size_t i = 0; i < git_status_list_entrycount(list.get()); i++)
	{
		const git_status_entry *entry = git_status_byindex(list.get(), i);
		const unsigned status = entry->status;
		const git_diff_delta *staged = entry->head_to_index, *changed = entry->index_to_workdir;
		if (status & GIT_STATUS_CONFLICTED || status & GIT_STATUS_IGNORED)
			continue;

		const string path = staged ? staged->new_file.path : changed->new_file.path;
		if (status == GIT_STATUS_WT_NEW)
		{
			untracked[path] = "?? " + path + END;
			continue;
		}

		const char x = status & GIT_STATUS_INDEX_NEW ? 'A' : status & GIT_STATUS_INDEX_DELETED ? 'D' : status & GIT_STATUS_INDEX_RENAMED ? 'R' : status & GIT_STATUS_INDEX_TYPECHANGE ? 'T' : status & GIT_STATUS_INDEX_MODIFIED ? 'M' : ' ';
		const char y = status & GIT_STATUS_WT_DELETED ? 'D' : status & GIT_STATUS_WT_TYPECHANGE ? 'T' : status & GIT_STATUS_WT_MODIFIED ? 'M' : ' ';
		if (x == ' ' && y == ' ')
			continue;

		tracked[path] = string{x, y, ' '} + path + END + (x == 'R' ? string(staged->old_file.path) + END : "");
		// Removed from the next commit, but the file is still there
		if (status & GIT_STATUS_WT_NEW)
			untracked[path] = "?? " + path + END;
	}

	Index current = index();
	git_index_conflict_iterator *conflicts = nullptr;
	check(git_index_conflict_iterator_new(&conflicts, current.get()));
	const git_index_entry *before, *ours, *theirs;
	while (git_index_conflict_next(&before, &ours, &theirs, conflicts) == 0)
	{
		const char *codes[] = {"", "DD", "AU", "UD", "UA", "DU", "AA", "UU"};
		const string path = (before ? before : ours ? ours : theirs)->path;
		tracked[path] = string(codes[(before ? 1 : 0) + (ours ? 2 : 0) + (theirs ? 4 : 0)]) + " " + path + END;
		untracked.erase(path);
	}
	git_index_conflict_iterator_free(conflicts);

	for (const auto &all : {tracked, untracked})
		for (const auto &entry : all)
			output += entry.second;
}

struct Decorations
{
	std::multimap<string, string> names;
	string current;

	Decorations(Git &git, bool isFull)
	{
		auto shorten = [&](const string &name) { return isFull ? name : name.substr(name.find('/', 5) + 1); };
		git_reference *raw = nullptr;
		if (git_reference_lookup(&raw, git.repository.get(), "HEAD") == 0)
		{
			Reference head(raw);
			const char *target = git_reference_symbolic_target(head.get());
			git_oid id;
			if (git_reference_name_to_id(&id, git.repository.get(), "HEAD") == 0)
			{
				current = target ? target : "";
				names.emplace(toText(id), target ? "HEAD -> " + shorten(target) : "HEAD");
			}
		}
		git_strarray all;
		git.check(git_reference_list(&all, git.repository.get()));
		vector<string> sorted(all.strings, all.strings + all.count);
		git_strarray_dispose(&all);
		std::sort(sorted.rbegin(), sorted.rend());
		for (const string &name : sorted)
		{
			git_object *found = nullptr;
			if (name == current || (!startsWith(name, "refs/heads/") && !startsWith(name, "refs/remotes/") && !startsWith(name, "refs/tags/")) || git_revparse_single(&found, git.repository.get(), name.c_str()) != 0)
				continue;
			Object object(found);
			git_object *peeled = nullptr;
			if (git_object_type(found) == GIT_OBJECT_TAG && git_object_peel(&peeled, found, GIT_OBJECT_ANY) == 0)
				object.reset(peeled);
			names.emplace(toText(*git_object_id(object.get())), (startsWith(name, "refs/tags/") ? "tag: " : "") + shorten(name));
		}
	}

	string get(const string &id) const
	{
		string text;
		auto range = names.equal_range(id);
		for (auto i = range.first; i != range.second; i++)
			text += (text.empty() ? "" : ", ") + i->second;

		return text;
	}
};

static string join(const git_commit *commit)
{
	string text;
	for (unsigned i = 0; i < git_commit_parentcount(commit); i++)
		text += (i ? " " : "") + toText(*git_commit_parent_id(commit, i));

	return text;
}

static string print(Git &git, const string &format, const git_commit *commit, const Decorations &decorations, const string &reflogName = "", const string &reflogMessage = "")
{
	const git_signature *author = git_commit_author(commit), *committer = git_commit_committer(commit);
	const string id = toText(*git_commit_id(commit));
	const std::pair<const char *, std::function<string()>> fields[] = {
		{"%n", [] { return "\n"; }}, {"%H", [&] { return id; }}, {"%h", [&] { return git.shortId(*git_commit_id(commit)); }}, {"%P", [&] { return join(commit); }},
		{"%aN", [&] { return author->name; }}, {"%an", [&] { return author->name; }}, {"%aE", [&] { return author->email; }}, {"%ae", [&] { return author->email; }},
		{"%at", [&] { return to_string(author->when.time); }}, {"%ct", [&] { return to_string(committer->when.time); }},
		{"%D", [&] { return decorations.get(id); }}, {"%B", [&] { return git_commit_message(commit); }}, {"%s", [&] { return git_commit_summary(const_cast<git_commit *>(commit)); }},
		{"%gd", [&] { return reflogName; }}, {"%gs", [&] { return reflogMessage; }}, {"%%", [] { return "%"; }}
	};

	string text;
	for (size_t i = 0; i < format.size();)
	{
		size_t length = 0;
		for (const auto &field : fields)
			if (format.compare(i, strlen(field.first), field.first) == 0)
			{
				text += field.second();
				length = strlen(field.first);
				break;
			}
		if (length == 0)
			text += format[i];
		i += length ? length : 1;
	}

	return text;
}

static Diff diffOf(Git &git, const git_commit *commit, bool isMergeShown, const vector<string> &paths)
{
	const unsigned parents = git_commit_parentcount(commit);
	if (parents > 1 && !isMergeShown)
		return nullptr;

	git_tree *tree = nullptr, *before = nullptr;
	git.check(git_commit_tree(&tree, commit));
	Tree now(tree), old;
	if (parents > 0)
	{
		git_commit *parent = nullptr;
		git.check(git_commit_parent(&parent, commit, 0));
		Commit owned(parent);
		git.check(git_commit_tree(&before, parent));
		old.reset(before);
	}
	git_diff_options settings = GIT_DIFF_OPTIONS_INIT;
	Strings specs(paths);
	settings.pathspec = specs.array;
	settings.flags |= GIT_DIFF_DISABLE_PATHSPEC_MATCH;
	git_diff *diff = nullptr;
	git.check(git_diff_tree_to_tree(&diff, git.repository.get(), old.get(), now.get(), &settings));

	return Diff(diff);
}

/**
 * Whether the commit is different from all of its parents there.
 */
static bool isAbout(Git &git, const git_commit *commit, const vector<string> &paths)
{
	git_tree *raw = nullptr;
	git.check(git_commit_tree(&raw, commit));
	Tree tree(raw);
	auto find = [&](git_tree *in, const string &path) -> string
	{
		git_tree_entry *entry = nullptr;
		if (in == nullptr || git_tree_entry_bypath(&entry, in, path.c_str()) != 0)
			return "";
		const string found = toText(*git_tree_entry_id(entry)) + to_string(git_tree_entry_filemode(entry));
		git_tree_entry_free(entry);

		return found;
	};
	auto isSame = [&](git_tree *other) { return std::all_of(paths.begin(), paths.end(), [&](const string &path) { return find(tree.get(), path) == find(other, path); }); };
	if (git_commit_parentcount(commit) == 0)
		return !isSame(nullptr);
	for (unsigned i = 0; i < git_commit_parentcount(commit); i++)
	{
		git_commit *parent = nullptr;
		git.check(git_commit_parent(&parent, commit, i));
		Commit owned(parent);
		git_tree *before = nullptr;
		git.check(git_commit_tree(&before, parent));
		Tree old(before);
		if (isSame(old.get()))
			return false;
	}

	return true;
}

static bool contains(const string &text, const string &part, bool isCaseIgnored)
{
	return std::search(text.begin(), text.end(), part.begin(), part.end(), [&](char a, char b) { return isCaseIgnored ? tolower(a) == tolower(b) : a == b; }) != text.end();
}

static string toZone(const git_time &time)
{
	char zone[24];
	const int offset = std::abs(time.offset);
	snprintf(zone, sizeof(zone), "%c%02d%02d", time.offset < 0 ? '-' : '+', offset / 60, offset % 60);

	return zone;
}

/**
 * What git shows when nothing else is wanted.
 */
static string printLong(const git_commit *commit)
{
	const git_signature *author = git_commit_author(commit);
	const time_t local = static_cast<time_t>(author->when.time + author->when.offset * 60);
	struct tm parts;
#ifdef _WIN32
	gmtime_s(&parts, &local);
#else
	gmtime_r(&local, &parts);
#endif
	char date[64];
	strftime(date, sizeof(date), "%a %b %d %H:%M:%S %Y ", &parts);
	// The day is only a number, without a 0
	if (date[8] == '0')
		memmove(date + 8, date + 9, strlen(date + 8));
	string text = "commit " + toText(*git_commit_id(commit)) + (git_commit_parentcount(commit) > 1 ? "\nMerge: " + toText(*git_commit_parent_id(commit, 0)).substr(0, 7) + " " + toText(*git_commit_parent_id(commit, 1)).substr(0, 7) : "") + "\nAuthor: " + author->name + " <" + author->email + ">\nDate:   " + date + toZone(author->when) + "\n\n";
	vector<string> lines = split(git_commit_message(commit), '\n');
	while (!lines.empty() && lines.back().empty())
		lines.pop_back();
	for (const string &line : lines)
		text += "    " + line + "\n";

	return text;
}

void Git::log(const Options &options, bool isShow)
{
	const bool isZero = options.has("-z");
	const string end = isZero ? string(1, END) : "\n";
	const string format = options.get("--format");
	const Decorations decorations(*this, options.get("--decorate") == "full");
	const bool isStat = options.has("--shortstat") || options.has("--numstat"), isPatch = options.has("-p");

	git_revwalk *raw = nullptr;
	check(git_revwalk_new(&raw, repository.get()));
	Walk walk(raw);
	unsigned order = options.has("--topo-order") ? GIT_SORT_TOPOLOGICAL : GIT_SORT_TIME;
	if (options.has("--author-date-order"))
		order = GIT_SORT_TOPOLOGICAL | GIT_SORT_TIME;
	if (options.has("--reverse"))
		order |= GIT_SORT_REVERSE;
	git_revwalk_sorting(walk.get(), order);

	vector<string> refs = options.rest;
	if (options.has("--stdin"))
		for (const string &line : split(command.input, '\n'))
			if (!line.empty())
				refs.push_back(line);
	if (refs.empty())
	{
		if (git_repository_head_unborn(repository.get()) == 1)
			throw Failure{128, "fatal: your current branch '" + shortBranch() + "' does not have any commits yet"};
		refs.push_back("HEAD");
	}
	for (const string &ref : refs)
	{
		if (ref[0] == '^')
			check(git_revwalk_hide(walk.get(), git_commit_id(parseCommit(ref.substr(1)).get())));
		else if (ref.find("...") != string::npos)
		{
			const size_t at = ref.find("...");
			Commit one = parseCommit(ref.substr(0, at)), two = parseCommit(ref.substr(at + 3));
			git_oid base;
			check(git_revwalk_push(walk.get(), git_commit_id(one.get())));
			check(git_revwalk_push(walk.get(), git_commit_id(two.get())));
			if (git_merge_base(&base, repository.get(), git_commit_id(one.get()), git_commit_id(two.get())) == 0)
				check(git_revwalk_hide(walk.get(), &base));
		}
		else if (ref.find("..") != string::npos)
		{
			const size_t at = ref.find("..");
			const string from = ref.substr(0, at), to = ref.substr(at + 2);
			check(git_revwalk_push(walk.get(), git_commit_id(parseCommit(to.empty() ? "HEAD" : to).get())));
			check(git_revwalk_hide(walk.get(), git_commit_id(parseCommit(from.empty() ? "HEAD" : from).get())));
		}
		else
			check(git_revwalk_push(walk.get(), git_commit_id(parseCommit(ref).get())));
	}

	vector<string> paths = relative(options.paths);
	int skip = atoi(options.get("--skip", "0").c_str()), most = isShow ? 1 : atoi(options.get("-n", "-1").c_str());
	const int parents = options.has("--max-parents") ? atoi(options.get("--max-parents").c_str()) : INT_MAX;
	const string author = options.get("--author"), message = options.get("--grep"), from = options.has("--ancestry-path") && refs.size() == 1 ? refs[0].substr(0, refs[0].find("..")) : "";
	Commit ancestor = from.empty() ? nullptr : parseCommit(from);
	git_oid id;
	while (most != 0 && git_revwalk_next(&id, walk.get()) == 0)
	{
		git_commit *found = nullptr;
		check(git_commit_lookup(&found, repository.get(), &id));
		Commit commit(found);
		const git_signature *by = git_commit_author(found);
		if (static_cast<int>(git_commit_parentcount(found)) > parents
			|| (!author.empty() && !contains(string(by->name) + " <" + by->email + ">", author, options.has("-i")))
			|| (!message.empty() && !contains(git_commit_message(found), message, options.has("-i")))
			|| (ancestor && git_graph_descendant_of(repository.get(), &id, git_commit_id(ancestor.get())) != 1)
			|| (!paths.empty() && !isAbout(*this, found, paths)))
			continue;
		if (skip-- > 0)
			continue;
		most--;

		const bool isMergeShown = isShow || options.get("--diff-merges") == "first-parent";
		Diff changes = isStat || isPatch || options.has("--follow") ? diffOf(*this, found, isMergeShown, options.has("--follow") ? vector<string>{} : paths) : nullptr;
		// The file had another name before, git shows what changed since then too
		const string path = paths.empty() ? "" : paths[0];
		if (options.has("--follow") && changes)
		{
			findRenames(changes.get(), options);
			for (size_t i = 0; i < git_diff_num_deltas(changes.get()); i++)
			{
				const git_diff_delta *delta = git_diff_get_delta(changes.get(), i);
				if (delta->status == GIT_DELTA_RENAMED && path == delta->new_file.path)
					paths[0] = delta->old_file.path;
			}
			changes = isStat || isPatch ? diffOf(*this, found, isMergeShown, paths[0] == path ? paths : vector<string>{paths[0], path}) : nullptr;
		}

		output += (options.has("--format") ? print(*this, format, found, decorations) : printLong(found)) + end;
		if (!changes || git_diff_num_deltas(changes.get()) == 0)
			continue;
		findRenames(changes.get(), options);
		if (options.has("--format"))
			output += isShow && git_commit_parentcount(found) > 1 ? end : "\n";
		printDiff(changes.get(), options);
	}
}

void Git::show(const Options &options)
{
	if (options.has("-s") || options.rest.empty())
		return log(options, true);

	for (const string &name : options.rest)
	{
		Object object = parse(name);
		if (git_object_type(object.get()) == GIT_OBJECT_COMMIT || git_object_type(object.get()) == GIT_OBJECT_TAG)
		{
			Options one = options;
			one.rest = {name};
			one.values["-p"];
			log(one, true);
		}
		else if (git_object_type(object.get()) == GIT_OBJECT_BLOB)
		{
			auto *blob = reinterpret_cast<git_blob *>(object.get());
			output.append(static_cast<const char *>(git_blob_rawcontent(blob)), git_blob_rawsize(blob));
		}
		else
			throw Failure{128, "fatal: " + name + " is a folder"};
	}
}

void Git::catFile(const Options &options)
{
	Object object = parse(options.rest.at(0));
	git_odb *database = nullptr;
	check(git_repository_odb(&database, repository.get()));
	size_t size = 0;
	git_object_t type;
	const int result = git_odb_read_header(&size, &type, database, git_object_id(object.get()));
	git_odb_free(database);
	check(result);
	output += (options.has("-t") ? string(git_object_type2string(type)) : to_string(size)) + "\n";
}

static string toMode(unsigned mode)
{
	char text[8];
	snprintf(text, sizeof(text), "%06o", mode);

	return text;
}

void Git::listTree(const Options &options)
{
	Tree tree = treeOf(options.rest.at(0));
	vector<string> paths = relative(options.paths.empty() ? vector<string>(options.rest.begin() + 1, options.rest.end()) : options.paths);
	std::function<void(const git_tree *, const string &)> list = [&](const git_tree *in, const string &folder)
	{
		for (size_t i = 0; i < git_tree_entrycount(in); i++)
		{
			const git_tree_entry *entry = git_tree_entry_byindex(in, i);
			const string path = folder + git_tree_entry_name(entry);
			const bool isTree = git_tree_entry_type(entry) == GIT_OBJECT_TREE;
			const bool isShown = paths.empty() || std::any_of(paths.begin(), paths.end(), [&](const string &wanted) { return path == wanted || startsWith(path, wanted + "/"); });
			const bool isParent = std::any_of(paths.begin(), paths.end(), [&](const string &wanted) { return startsWith(wanted, path + "/"); });
			if (isTree && (options.has("-r") ? isShown || isParent : isParent))
			{
				git_tree *raw = nullptr;
				check(git_tree_lookup(&raw, repository.get(), git_tree_entry_id(entry)));
				Tree inside(raw);
				list(raw, path + "/");
				continue;
			}
			if (!isShown)
				continue;

			char size[24] = "      -";
			if (git_tree_entry_type(entry) == GIT_OBJECT_BLOB)
			{
				git_blob *raw = nullptr;
				check(git_blob_lookup(&raw, repository.get(), git_tree_entry_id(entry)));
				Blob blob(raw);
				snprintf(size, sizeof(size), "%7llu", static_cast<unsigned long long>(git_blob_rawsize(raw)));
			}
			output += toMode(git_tree_entry_filemode(entry)) + " " + git_object_type2string(git_tree_entry_type(entry)) + " " + toText(*git_tree_entry_id(entry)) + (options.has("-l") ? " " + string(size) : "") + "\t" + path + "\n";
		}
	};
	list(tree.get(), "");
}

void Git::listFiles(const Options &options)
{
	Index current = index();
	const vector<string> paths = relative(options.paths);
	for (size_t i = 0; i < git_index_entrycount(current.get()); i++)
	{
		const git_index_entry *entry = git_index_get_byindex(current.get(), i);
		if (matches(entry->path, paths))
			output += (options.has("--stage") ? toMode(entry->mode) + " " + toText(entry->id) + " " + to_string(git_index_entry_stage(entry)) + "\t" : "") + entry->path + "\n";
	}
}

void Git::mergeBase(const Options &options)
{
	vector<git_oid> ids;
	for (const string &name : options.rest)
		ids.push_back(*git_commit_id(parseCommit(name).get()));
	git_oid base;
	const int result = options.has("--octopus") ? git_merge_base_octopus(&base, repository.get(), ids.size(), ids.data()) : git_merge_base_many(&base, repository.get(), ids.size(), ids.data());
	if (result == GIT_ENOTFOUND)
		code = 1;
	else
	{
		check(result);
		output += toText(base) + "\n";
	}
}

void Git::revList(const Options &options)
{
	if (options.has("--left-right") && options.has("--count"))
	{
		const string range = options.rest.at(0);
		const size_t at = range.find("...");
		size_t ahead = 0, behind = 0;
		check(git_graph_ahead_behind(&ahead, &behind, repository.get(), git_commit_id(parseCommit(range.substr(0, at)).get()), git_commit_id(parseCommit(range.substr(at + 3)).get())));
		output += to_string(ahead) + "\t" + to_string(behind) + "\n";
		return;
	}
	Options all = options;
	all.values["--format"] = "%H";
	const size_t start = output.size();
	log(all, false);
	if (options.has("--count"))
	{
		const auto count = std::count(output.begin() + static_cast<long>(start), output.end(), '\n');
		output.resize(start);
		output += to_string(count) + "\n";
	}
}

void Git::symbolicRef(const Options &options)
{
	git_reference *raw = nullptr;
	const string name = options.rest.at(0);
	const int result = git_reference_lookup(&raw, repository.get(), name.c_str());
	Reference reference(raw);
	if (result != 0 || git_reference_symbolic_target(raw) == nullptr)
		throw Failure{128, "fatal: ref " + name + " is not a symbolic ref"};
	const string target = git_reference_symbolic_target(raw);
	output += (options.has("--short") ? target.substr(target.find('/', 5) + 1) : target) + "\n";
}

string Git::upstreamOf(const string &branch)
{
	Buffer name;

	return git_branch_upstream_name(&name.value, repository.get(), branch.c_str()) == 0 ? name.text() : "";
}

void Git::forEachRef(const Options &options)
{
	git_strarray list;
	check(git_reference_list(&list, repository.get()));
	vector<string> names(list.strings, list.strings + list.count);
	git_strarray_dispose(&list);
	std::sort(names.begin(), names.end());

	auto lower = [&](string text)
	{
		if (options.has("--ignore-case"))
			std::transform(text.begin(), text.end(), text.begin(), [](unsigned char letter) { return static_cast<char>(tolower(letter)); });

		return text;
	};
	auto isWanted = [&](const string &name)
	{
		return options.rest.empty() || std::any_of(options.rest.begin(), options.rest.end(), [&](string pattern)
		{
			pattern = lower(pattern);
			while (!pattern.empty() && pattern.back() == '/')
				pattern.pop_back();
			const string text = lower(name);
			if (text == pattern || startsWith(text, pattern + "/"))
				return true;
			git_pathspec *raw = nullptr;
			Strings one({pattern});
			if (pattern.find('*') == string::npos || git_pathspec_new(&raw, &one.array) != 0)
				return false;
			const bool isMatch = git_pathspec_matches_path(raw, 0, text.c_str()) == 1;
			git_pathspec_free(raw);

			return isMatch;
		});
	};

	struct Entry
	{
		string name;
		Object object, target;
		git_time_t date = 0;
	};
	vector<Entry> entries;
	Commit contained = options.has("--contains") ? parseCommit(options.get("--contains")) : nullptr;
	const string sort = options.get("--sort");
	for (const string &name : names)
	{
		git_reference *reference = nullptr;
		git_oid id;
		git_object *raw = nullptr;
		if (!isWanted(name) || git_reference_name_to_id(&id, repository.get(), name.c_str()) != 0 || git_object_lookup(&raw, repository.get(), &id, GIT_OBJECT_ANY) != 0)
			continue;
		(void)reference;
		Entry entry;
		entry.name = name;
		entry.object.reset(raw);
		if (git_object_type(raw) == GIT_OBJECT_TAG)
		{
			git_object *peeled = nullptr;
			if (git_object_peel(&peeled, raw, GIT_OBJECT_ANY) == 0)
				entry.target.reset(peeled);
			const git_signature *tagger = git_tag_tagger(reinterpret_cast<git_tag *>(raw));
			if (tagger && sort.find("creatordate") != string::npos)
				entry.date = tagger->when.time;
		}
		else if (git_object_type(raw) == GIT_OBJECT_COMMIT)
			entry.date = git_commit_time(reinterpret_cast<git_commit *>(raw));
		if (contained)
		{
			git_object *commit = nullptr;
			if (git_object_peel(&commit, raw, GIT_OBJECT_COMMIT) != 0)
				continue;
			Object owned(commit);
			if (!git_oid_equal(git_object_id(commit), git_commit_id(contained.get())) && git_graph_descendant_of(repository.get(), git_object_id(commit), git_commit_id(contained.get())) != 1)
				continue;
		}
		entries.push_back(std::move(entry));
	}
	if (sort.find("date") != string::npos)
		std::stable_sort(entries.begin(), entries.end(), [&](const Entry &a, const Entry &b) { return sort[0] == '-' ? a.date > b.date : a.date < b.date; });
	else if (sort == "-refname")
		std::reverse(entries.begin(), entries.end());

	const string format = options.get("--format", "%(objectname) %(refname)");
	size_t most = options.has("--count") ? static_cast<size_t>(atoi(options.get("--count").c_str())) : entries.size();
	for (size_t i = 0; i < entries.size() && i < most; i++)
	{
		const Entry &entry = entries[i];
		auto get = [&](string field) -> string
		{
			const bool isTarget = field[0] == '*';
			git_object *object = isTarget ? entry.target.get() : entry.object.get();
			if (isTarget)
				field.erase(0, 1);
			if (field == "refname")
				return entry.name;
			if (field == "refname:short")
				return startsWith(entry.name, "refs/remotes/") && entry.name.size() > 5 && entry.name.compare(entry.name.size() - 5, 5, "/HEAD") == 0 ? entry.name.substr(13, entry.name.size() - 18) : entry.name.substr(entry.name.find('/', 5) + 1);
			if (startsWith(field, "upstream"))
			{
				const string upstream = startsWith(entry.name, "refs/heads/") ? upstreamOf(entry.name) : "";
				if (field == "upstream:track")
				{
					git_oid theirs;
					size_t ahead = 0, behind = 0;
					if (upstream.empty())
						return "";
					if (git_reference_name_to_id(&theirs, repository.get(), upstream.c_str()) != 0)
						return "[gone]";
					check(git_graph_ahead_behind(&ahead, &behind, repository.get(), git_object_id(entry.object.get()), &theirs));
					const string texts[] = {ahead ? "ahead " + to_string(ahead) : "", behind ? "behind " + to_string(behind) : ""};

					return ahead || behind ? "[" + texts[0] + (ahead && behind ? ", " : "") + texts[1] + "]" : "";
				}
				const string branch = "branch." + entry.name.substr(entry.name.find('/', 5) + 1);
				if (field == "upstream:remotename")
					return setting(branch + ".remote");
				if (field == "upstream:remoteref")
					return setting(branch + ".merge");

				return field == "upstream:short" && !upstream.empty() ? upstream.substr(upstream.find('/', 5) + 1) : upstream;
			}
			if (object == nullptr)
				return "";
			if (startsWith(field, "objectname"))
				return field == "objectname" ? toText(*git_object_id(object)) : shortId(*git_object_id(object));
			if (field == "objecttype")
				return git_object_type2string(git_object_type(object));
			const bool isCommit = git_object_type(object) == GIT_OBJECT_COMMIT;
			auto *commit = reinterpret_cast<git_commit *>(object);
			if (field == "subject")
			{
				if (isCommit)
					return git_commit_summary(commit);
				const char *text = git_object_type(object) == GIT_OBJECT_TAG ? git_tag_message(reinterpret_cast<git_tag *>(object)) : nullptr;

				return text ? split(text, '\n')[0] : "";
			}
			if (!isCommit)
				return "";
			if (field == "parent")
				return join(commit);
			if (field == "authorname")
				return git_commit_author(commit)->name;
			if (startsWith(field, "committerdate"))
				return to_string(git_commit_time(commit));

			return "";
		};
		for (size_t at = 0; at < format.size();)
		{
			const size_t close = format.compare(at, 2, "%(") == 0 ? format.find(')', at) : string::npos;
			if (close != string::npos)
			{
				output += get(format.substr(at + 2, close - at - 2));
				at = close + 1;
			}
			else if (format.compare(at, 3, "%00") == 0)
			{
				output += END;
				at += 3;
			}
			else
				output += format[at++];
		}
		output += "\n";
	}
}

void Git::blame(const Options &options)
{
	const string path = relative(options.paths).at(0);
	git_blame_options settings = GIT_BLAME_OPTIONS_INIT;
	if (options.has("-w"))
		settings.flags |= GIT_BLAME_IGNORE_WHITESPACE;
	if (!options.rest.empty())
		settings.newest_commit = *git_commit_id(parseCommit(options.rest[0]).get());
	git_blame *raw = nullptr;
	git_object *file = nullptr;
	// libgit2 leaks when it's missing
	const bool exists = git_revparse_single(&file, repository.get(), ((options.rest.empty() ? "HEAD" : options.rest[0]) + ":" + path).c_str()) == 0;
	git_object_free(file);
	if (!exists || git_blame_file(&raw, repository.get(), path.c_str(), &settings) != 0)
		throw Failure{128, "fatal: no such path '" + path + "' in HEAD"};
	Blame blame(raw);

	std::set<string> known;
	auto print = [&](const char *kind, const git_signature *by)
	{
		output += string(kind) + " " + by->name + "\n" + kind + "-mail <" + by->email + ">\n" + kind + "-time " + to_string(by->when.time) + "\n" + kind + "-tz " + toZone(by->when) + "\n";
	};
	for (size_t i = 0; i < git_blame_hunkcount(raw); i++)
	{
		const git_blame_hunk *hunk = git_blame_hunk_byindex(raw, i);
		const string id = toText(hunk->final_commit_id);
		output += id + " " + to_string(hunk->orig_start_line_number) + " " + to_string(hunk->final_start_line_number) + " " + to_string(hunk->lines_in_hunk) + "\n";
		if (known.insert(id).second)
		{
			Commit commit = parseCommit(id);
			print("author", git_commit_author(commit.get()));
			print("committer", git_commit_committer(commit.get()));
			output += "summary " + string(git_commit_summary(commit.get())) + "\n";
			if (git_commit_parentcount(commit.get()) == 0)
				output += "boundary\n";
		}
		output += "filename " + string(hunk->orig_path ? hunk->orig_path : path) + "\n";
	}
}

void Git::reflog(const Options &options)
{
	git_reference *found = nullptr;
	check(git_reference_dwim(&found, repository.get(), options.rest.at(0).c_str()));
	Reference reference(found);
	git_reflog *raw = nullptr;
	check(git_reflog_read(&raw, repository.get(), git_reference_name(found)));
	Reflog log(raw);
	// Only used to find where a branch was made: "branch: Created from *."
	string wanted = options.get("--grep-reflog");
	wanted = wanted.substr(0, wanted.find('*'));
	for (size_t i = 0; i < git_reflog_entrycount(raw); i++)
	{
		const git_reflog_entry *entry = git_reflog_entry_byindex(raw, i);
		const char *message = git_reflog_entry_message(entry);
		if (message && string(message).find(wanted) != string::npos)
			output += shortId(*git_reflog_entry_id_new(entry)) + " " + options.rest[0] + "@{" + to_string(i) + "}: " + message + "\n";
	}
}

void Git::findRenames(git_diff *diff, const Options &options)
{
	git_diff_find_options settings = GIT_DIFF_FIND_OPTIONS_INIT;
	settings.flags = GIT_DIFF_FIND_RENAMES;
	if (options.has("--find-renames"))
		settings.rename_threshold = static_cast<uint16_t>(atoi(options.get("--find-renames").c_str()));
	check(git_diff_find_similar(diff, &settings));
}

Diff Git::createDiff(const Options &options, bool isTree)
{
	git_diff_options settings = GIT_DIFF_OPTIONS_INIT;
	Strings paths(relative(options.paths));
	settings.pathspec = paths.array;
	settings.flags |= GIT_DIFF_DISABLE_PATHSPEC_MATCH;
	settings.flags |= GIT_DIFF_UPDATE_INDEX;

	git_diff *diff = nullptr;
	vector<string> refs = options.rest;
	if (refs.size() == 1 && refs[0].find("..") != string::npos)
	{
		const size_t at = refs[0].find("..");
		const bool isFromBase = refs[0].compare(at, 3, "...") == 0;
		string from = refs[0].substr(0, at), to = refs[0].substr(at + (isFromBase ? 3 : 2));
		from = from.empty() ? "HEAD" : from;
		to = to.empty() ? "HEAD" : to;
		git_oid base;
		if (isFromBase)
		{
			check(git_merge_base(&base, repository.get(), git_commit_id(parseCommit(from).get()), git_commit_id(parseCommit(to).get())));
			from = toText(base);
		}
		refs = {from, to};
	}
	if (isTree && refs.size() == 1)
	{
		Commit commit = parseCommit(refs[0]);
		// It says which one it's about first
		output += toText(*git_commit_id(commit.get())) + (options.has("-z") ? END : '\n');

		return diffOf(*this, commit.get(), false, relative(options.paths));
	}

	Tree old = refs.empty() ? nullptr : treeOf(refs[0]);
	if (refs.size() > 1)
	{
		Tree now = treeOf(refs[1]);
		check(git_diff_tree_to_tree(&diff, repository.get(), old.get(), now.get(), &settings));
	}
	else if (options.has("--cached"))
	{
		if (refs.empty())
			if (Commit last = head())
			{
				git_tree *raw = nullptr;
				check(git_commit_tree(&raw, last.get()));
				old.reset(raw);
			}
		check(git_diff_tree_to_index(&diff, repository.get(), old.get(), nullptr, &settings));
	}
	else if (refs.empty())
		check(git_diff_index_to_workdir(&diff, repository.get(), nullptr, &settings));
	else
		check(git_diff_tree_to_workdir_with_index(&diff, repository.get(), old.get(), &settings));

	return Diff(diff);
}

void Git::diff(const Options &options, bool isTree)
{
	Diff diff = createDiff(options, isTree);
	if (!diff)
		return;
	if (!isTree || options.has("--find-renames"))
		findRenames(diff.get(), options);
	Options all = options;
	if (isTree)
		all.values["--full-index"];
	printDiff(diff.get(), all);
}

void Git::printDiff(git_diff *diff, const Options &options)
{
	const bool isZero = options.has("-z"), isRaw = options.has("--raw"), isNames = options.has("--name-status"), isNumbers = options.has("--numstat"), isShort = options.has("--shortstat");
	const size_t count = git_diff_num_deltas(diff);
	auto getLetter = [](const git_diff_delta *delta) { return delta->status == GIT_DELTA_CONFLICTED ? 'U' : git_diff_status_char(delta->status); };
	if (isRaw || isNames)
		for (size_t i = 0; i < count; i++)
		{
			const git_diff_delta *delta = git_diff_get_delta(diff, i);
			const char letter = getLetter(delta);
			if (options.has("--diff-filter") && options.get("--diff-filter").find(letter) == string::npos)
				continue;
			const bool isTwo = letter == 'R' || letter == 'C';
			char similarity[8] = "";
			if (isTwo)
				snprintf(similarity, sizeof(similarity), "%03d", delta->similarity);
			auto getId = [&](const git_diff_file &file) { return git_oid_is_zero(&file.id) || !(file.flags & GIT_DIFF_FLAG_VALID_ID) ? string(options.has("--full-index") ? GIT_OID_SHA1_HEXSIZE : 7, '0') : options.has("--full-index") ? toText(file.id) : shortId(file.id); };
			if (isRaw)
				output += ":" + toMode(delta->old_file.mode) + " " + toMode(delta->new_file.mode) + " " + getId(delta->old_file) + " " + getId(delta->new_file) + " ";
			output += string(1, letter) + similarity + (isZero ? END : '\t');
			if (isTwo)
				output += string(delta->old_file.path) + (isZero ? END : '\t');
			output += string(delta->new_file.path ? delta->new_file.path : delta->old_file.path) + (isZero ? END : '\n');
		}

	if (isNumbers)
		for (size_t i = 0; i < count; i++)
		{
			git_patch *raw = nullptr;
			check(git_patch_from_diff(&raw, diff, i));
			Patch patch(raw);
			const git_diff_delta *delta = git_diff_get_delta(diff, i);
			if (options.has("--diff-filter") && options.get("--diff-filter").find(getLetter(delta)) == string::npos)
				continue;
			size_t added = 0, removed = 0;
			if (raw)
				check(git_patch_line_stats(nullptr, &added, &removed, raw));
			const bool isBinary = !raw || (git_patch_get_delta(raw)->flags & GIT_DIFF_FLAG_BINARY) != 0;
			output += isBinary ? "-\t-\t" : to_string(added) + "\t" + to_string(removed) + "\t";
			if (delta->status == GIT_DELTA_RENAMED)
				output += isZero ? string(1, END) + delta->old_file.path + END : string(delta->old_file.path) + " => ";
			output += string(delta->new_file.path) + (isZero ? END : '\n');
		}

	if (isShort && count > 0)
	{
		git_diff_stats *stats = nullptr;
		check(git_diff_get_stats(&stats, diff));
		const size_t files = git_diff_stats_files_changed(stats), added = git_diff_stats_insertions(stats), removed = git_diff_stats_deletions(stats);
		git_diff_stats_free(stats);
		output += " " + to_string(files) + (files == 1 ? " file changed" : " files changed");
		if (added > 0 || removed == 0)
			output += ", " + to_string(added) + (added == 1 ? " insertion(+)" : " insertions(+)");
		if (removed > 0 || added == 0)
			output += ", " + to_string(removed) + (removed == 1 ? " deletion(-)" : " deletions(-)");
		output += "\n";
	}

	if (!isRaw && !isNames && !isNumbers && !isShort)
	{
		Buffer text;
		check(git_diff_to_buf(&text.value, diff, GIT_DIFF_FORMAT_PATCH));
		output += text.text();
	}
}
