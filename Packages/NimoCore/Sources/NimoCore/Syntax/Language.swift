import Foundation

/// What a piece of text is, for colouring.
public enum TokenKind: String, Sendable, CaseIterable {
    case comment, string, number, keyword, type, constant, function, property, attribute, variable
    case tag, heading, emphasis, strong, link, code, punctuation, meta
    case error, warning, info, debug, added, removed
}

public struct Token: Sendable, Equatable, CustomStringConvertible {
    /// UTF-16 offset in the document.
    public var location: Int
    public var length: Int
    public var kind: TokenKind
    public init(_ location: Int, _ length: Int, _ kind: TokenKind) {
        self.location = location
        self.length = length
        self.kind = kind
    }
    public var description: String { "\(kind)@\(location)+\(length)" }
}

/// Lexer state carried from the end of one line to the start of the next
/// (for things that span lines: block comments, triple-quoted strings, fenced code…).
public indirect enum LexState: Sendable, Hashable {
    case normal
    case blockComment(Int)    // index into Language.blockComments
    case string(Int)          // index into Language.strings (multi-line ones)
    case markdownFence
    case markupComment
    case markupTag
    /// Inside an HTML `<style …` or `<script …` start tag: its content follows the `>`.
    case markupTagOpening(EmbeddedLanguage)
    /// CSS inside `<style>`, JavaScript inside `<script>`: the inner lexer's own state.
    case embedded(EmbeddedLanguage, LexState)
}

/// A language written inside HTML.
public enum EmbeddedLanguage: Sendable, Hashable {
    case css, javaScript

    /// The tag that holds it.
    var tagName: String { self == .css ? "style" : "script" }
    var language: Language { self == .css ? Self.cssLanguage : Self.javaScriptLanguage }
    private static let cssLanguage = Language.with(id: "css") ?? .plain
    private static let javaScriptLanguage = Language.with(id: "javascript") ?? .plain
}

/// How the lexer treats a language.
public enum LanguageFamily: Sendable {
    case plain, code, json, yaml, ini, markup, css, markdown, log, diff, csv
}

public struct StringRule: Sendable {
    public let delimiter: String
    public let multiline: Bool
    /// Backslash escapes (\" inside "…").
    public let backslashEscapes: Bool
    /// The delimiter doubled is an escape ('it''s' in SQL).
    public let doubledEscapes: Bool
    public init(_ delimiter: String, multiline: Bool = false, backslashEscapes: Bool = true, doubledEscapes: Bool = false) {
        self.delimiter = delimiter
        self.multiline = multiline
        self.backslashEscapes = backslashEscapes
        self.doubledEscapes = doubledEscapes
    }
}

/// A language Nimopad can colour.
public struct Language: Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let family: LanguageFamily
    public let extensions: Set<String>
    public let fileNames: Set<String>
    public let shebangs: [String]
    public let lineComments: [String]
    public let blockComments: [(open: String, close: String)]
    public let strings: [StringRule]
    public let keywords: Set<String>
    public let types: Set<String>
    public let constants: Set<String>
    public let caseInsensitive: Bool
    public let capitalizedAreTypes: Bool
    public let variablePrefixes: Set<Character>
    public let decoratorPrefix: Character?

    public init(id: String, name: String, family: LanguageFamily = .code, extensions: Set<String> = [],
                fileNames: Set<String> = [], shebangs: [String] = [], lineComments: [String] = [],
                blockComments: [(open: String, close: String)] = [], strings: [StringRule] = [],
                keywords: String = "", types: String = "", constants: String = "",
                caseInsensitive: Bool = false, capitalizedAreTypes: Bool = false,
                variablePrefixes: Set<Character> = [], decoratorPrefix: Character? = nil) {
        self.id = id
        self.name = name
        self.family = family
        self.extensions = extensions
        self.fileNames = fileNames
        self.shebangs = shebangs
        self.lineComments = lineComments
        self.blockComments = blockComments
        // Longest delimiters first so """ wins over ".
        self.strings = strings.sorted { $0.delimiter.count > $1.delimiter.count }
        func words(_ s: String) -> Set<String> {
            Set(s.split(whereSeparator: \.isWhitespace).map { caseInsensitive ? $0.lowercased() : String($0) })
        }
        self.keywords = words(keywords)
        self.types = words(types)
        self.constants = words(constants)
        self.caseInsensitive = caseInsensitive
        self.capitalizedAreTypes = capitalizedAreTypes
        self.variablePrefixes = variablePrefixes
        self.decoratorPrefix = decoratorPrefix
    }

    public static func == (a: Language, b: Language) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - Detection

extension Language {
    /// Picks the language for a file from its name, its first line (shebang) and content.
    public static func detect(fileName: String?, content: String) -> Language {
        if let fileName {
            let name = (fileName as NSString).lastPathComponent
            let lower = name.lowercased()
            if let byName = all.first(where: { $0.fileNames.contains(name) || $0.fileNames.contains(lower) }) { return byName }
            let ext = (lower as NSString).pathExtension
            if !ext.isEmpty, let byExt = all.first(where: { $0.extensions.contains(ext) }) { return byExt }
        }
        let firstLine = content.prefix(200).split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if firstLine.hasPrefix("#!") {
            for language in all where language.shebangs.contains(where: { firstLine.contains($0) }) { return language }
        }
        let start = content.prefix(500).trimmingCharacters(in: .whitespacesAndNewlines)
        if start.hasPrefix("<?xml") { return xml }
        if start.lowercased().hasPrefix("<!doctype html") || start.lowercased().hasPrefix("<html") { return html }
        if (start.hasPrefix("{") || start.hasPrefix("[")) && looksLikeJSON(content) { return json }
        return plain
    }

    private static func looksLikeJSON(_ content: String) -> Bool {
        let sample = content.prefix(2_000)
        return sample.contains("\":") || sample.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[")
    }

    public static func with(id: String) -> Language? { all.first { $0.id == id } }
}

// MARK: - Definitions

extension Language {
    public static let plain = Language(id: "plain", name: "Plain Text", family: .plain, extensions: ["txt", "text"])

    static let cStrings = [StringRule("\""), StringRule("'")]
    static let cComments: [(open: String, close: String)] = [("/*", "*/")]

    public static let python = Language(
        id: "python", name: "Python", extensions: ["py", "pyw", "pyi"], shebangs: ["python"],
        lineComments: ["#"],
        strings: [StringRule("\"\"\"", multiline: true), StringRule("'''", multiline: true), StringRule("\""), StringRule("'")],
        keywords: "and as assert async await break class continue def del elif else except finally for from global if import in is lambda match case nonlocal not or pass raise return try while with yield",
        types: "int float str bool list dict set tuple bytes object type Exception",
        constants: "True False None self cls",
        capitalizedAreTypes: true, decoratorPrefix: "@")

    public static let javascript = Language(
        id: "javascript", name: "JavaScript", extensions: ["js", "mjs", "cjs", "jsx"], shebangs: ["node"],
        lineComments: ["//"], blockComments: cComments,
        strings: [StringRule("`", multiline: true), StringRule("\""), StringRule("'")],
        keywords: "async await break case catch class const continue debugger default delete do else export extends finally for from function get if import in instanceof let new of return set static super switch this throw try typeof var void while with yield",
        types: "Array Object String Number Boolean Promise Map Set Date RegExp Error JSON Math Symbol",
        constants: "true false null undefined NaN Infinity",
        capitalizedAreTypes: true, decoratorPrefix: "@")

    public static let typescript = Language(
        id: "typescript", name: "TypeScript", extensions: ["ts", "tsx", "mts", "cts"],
        lineComments: ["//"], blockComments: cComments,
        strings: [StringRule("`", multiline: true), StringRule("\""), StringRule("'")],
        keywords: "abstract as async await break case catch class const continue declare default delete do else enum export extends finally for from function get if implements import in infer instanceof interface is keyof let namespace new of private protected public readonly return satisfies set static super switch this throw try type typeof var void while yield",
        types: "string number boolean any unknown never void object symbol bigint Array Promise Record Partial Readonly Map Set",
        constants: "true false null undefined",
        capitalizedAreTypes: true, decoratorPrefix: "@")

    public static let json = Language(
        id: "json", name: "JSON", family: .json, extensions: ["json", "jsonc", "json5", "geojson", "webmanifest"],
        fileNames: [".prettierrc", ".eslintrc", ".babelrc"],
        lineComments: ["//"], blockComments: cComments, strings: [StringRule("\"")],
        constants: "true false null")

    public static let sql = Language(
        id: "sql", name: "SQL", extensions: ["sql", "ddl", "dml", "psql", "mysql"],
        lineComments: ["--", "#"], blockComments: cComments,
        strings: [StringRule("'", backslashEscapes: false, doubledEscapes: true)],
        keywords: "select from where and or not in is null like ilike between exists insert into values update set delete create alter drop table view index sequence schema database primary key foreign references unique check default constraint join inner left right full outer cross on using group by order asc desc having limit offset fetch first next rows only union all intersect except distinct as case when then else end begin commit rollback transaction grant revoke with recursive returning if replace truncate cascade trigger function procedure return returns declare language over partition window",
        types: "int integer bigint smallint tinyint serial bigserial decimal numeric real float double precision char varchar nvarchar text boolean bool date time timestamp timestamptz interval uuid json jsonb blob bytea money",
        constants: "true false null current_date current_time current_timestamp",
        caseInsensitive: true)

    public static let swift = Language(
        id: "swift", name: "Swift", extensions: ["swift"],
        lineComments: ["//"], blockComments: cComments,
        strings: [StringRule("\"\"\"", multiline: true), StringRule("\"")],
        keywords: "actor any as associatedtype async await break case catch class continue convenience default defer deinit didSet do dynamic else enum extension fallthrough fileprivate final for func get guard if import in indirect init inout internal is lazy let mutating nonisolated nonmutating open operator override private protocol public repeat required rethrows return some static struct subscript super switch throw throws try typealias var weak where while willSet consuming borrowing sending",
        types: "Int Int8 Int16 Int32 Int64 UInt Double Float Bool String Character Array Dictionary Set Optional Result Any AnyObject Void Never Self Data URL Date",
        constants: "true false nil self",
        capitalizedAreTypes: true, decoratorPrefix: "@")

    public static let go = Language(
        id: "go", name: "Go", extensions: ["go"],
        lineComments: ["//"], blockComments: cComments,
        strings: [StringRule("`", multiline: true, backslashEscapes: false), StringRule("\""), StringRule("'")],
        keywords: "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var",
        types: "bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr any",
        constants: "true false nil iota", capitalizedAreTypes: false)

    public static let rust = Language(
        id: "rust", name: "Rust", extensions: ["rs"],
        lineComments: ["//"], blockComments: cComments, strings: [StringRule("\"")],
        keywords: "as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return static struct super trait type unsafe use where while",
        types: "i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str String Vec Option Result Box Rc Arc HashMap Self",
        constants: "true false None Some Ok Err self", capitalizedAreTypes: true, decoratorPrefix: "#")

    public static let c = Language(
        id: "c", name: "C", extensions: ["c", "h"],
        lineComments: ["//"], blockComments: cComments, strings: cStrings,
        keywords: "auto break case const continue default do else enum extern for goto if inline register restrict return sizeof static struct switch typedef union volatile while #include #define #ifdef #ifndef #endif #if #else #elif #pragma",
        types: "char double float int long short signed unsigned void bool size_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t FILE",
        constants: "true false NULL")

    public static let cpp = Language(
        id: "cpp", name: "C++", extensions: ["cpp", "cc", "cxx", "hpp", "hh", "hxx", "ino"],
        lineComments: ["//"], blockComments: cComments, strings: cStrings,
        keywords: "alignas auto break case catch class const constexpr const_cast continue decltype default delete do dynamic_cast else enum explicit export extern for friend goto if inline mutable namespace new noexcept operator private protected public reinterpret_cast return sizeof static static_assert static_cast struct switch template this throw try typedef typeid typename union using virtual volatile while #include #define #ifdef #ifndef #endif #if #else #pragma",
        types: "bool char double float int long short signed unsigned void wchar_t size_t string vector map set unique_ptr shared_ptr std",
        constants: "true false nullptr NULL", capitalizedAreTypes: true)

    public static let csharp = Language(
        id: "csharp", name: "C#", extensions: ["cs", "csx"],
        lineComments: ["//"], blockComments: cComments, strings: [StringRule("\"\"\"", multiline: true), StringRule("\""), StringRule("'")],
        keywords: "abstract as async await base break case catch checked class const continue default delegate do else enum event explicit extern finally fixed for foreach get goto if implicit in init interface internal is lock namespace new operator out override params private protected public readonly record ref return sealed set sizeof stackalloc static struct switch this throw try typeof unchecked unsafe using var virtual void volatile when where while yield",
        types: "bool byte char decimal double float int long object sbyte short string uint ulong ushort dynamic Task List Dictionary",
        constants: "true false null", capitalizedAreTypes: true, decoratorPrefix: nil)

    public static let java = Language(
        id: "java", name: "Java", extensions: ["java"],
        lineComments: ["//"], blockComments: cComments, strings: [StringRule("\"\"\"", multiline: true), StringRule("\""), StringRule("'")],
        keywords: "abstract assert break case catch class const continue default do else enum extends final finally for goto if implements import instanceof interface native new package private protected public record return sealed static strictfp super switch synchronized this throw throws transient try var void volatile while yield",
        types: "boolean byte char double float int long short String Object Integer Long Double Boolean List Map Set",
        constants: "true false null", capitalizedAreTypes: true, decoratorPrefix: "@")

    public static let kotlin = Language(
        id: "kotlin", name: "Kotlin", extensions: ["kt", "kts"],
        lineComments: ["//"], blockComments: cComments, strings: [StringRule("\"\"\"", multiline: true), StringRule("\""), StringRule("'")],
        keywords: "abstract as break by catch class companion const constructor continue data do else enum external final finally for fun get if import in infix init inline inner interface internal is lateinit object open operator out override package private protected public reified return sealed set super suspend this throw try typealias val var vararg when where while",
        types: "Int Long Short Byte Double Float Boolean Char String Unit Any Nothing List Map Set Array",
        constants: "true false null", capitalizedAreTypes: true, decoratorPrefix: "@")

    public static let php = Language(
        id: "php", name: "PHP", extensions: ["php", "phtml"], shebangs: ["php"],
        lineComments: ["//", "#"], blockComments: cComments, strings: cStrings,
        keywords: "abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum extends final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new or print private protected public readonly require require_once return static switch throw trait try unset use var while yield",
        types: "int float string bool array object mixed void iterable",
        constants: "true false null TRUE FALSE NULL", capitalizedAreTypes: true, variablePrefixes: ["$"])

    public static let ruby = Language(
        id: "ruby", name: "Ruby", extensions: ["rb", "rake", "gemspec"], fileNames: ["Gemfile", "Rakefile"], shebangs: ["ruby"],
        lineComments: ["#"], strings: cStrings,
        keywords: "alias and begin break case class def defined? do else elsif end ensure for if in module next not or redo rescue retry return self super then undef unless until when while yield require attr_accessor attr_reader private protected public",
        constants: "true false nil", capitalizedAreTypes: true, variablePrefixes: ["@", "$"])

    public static let shell = Language(
        id: "shell", name: "Shell", extensions: ["sh", "bash", "zsh", "ksh", "fish", "command"],
        fileNames: [".bashrc", ".zshrc", ".profile", ".bash_profile", ".zprofile", ".env"], shebangs: ["bash", "/sh", "zsh", "env sh", "ksh"],
        lineComments: ["#"], strings: [StringRule("\""), StringRule("'", backslashEscapes: false)],
        keywords: "if then else elif fi case esac for while until do done in function return exit export local readonly declare set unset shift source alias echo printf cd test break continue eval exec trap",
        constants: "true false", variablePrefixes: ["$"])

    public static let powershell = Language(
        id: "powershell", name: "PowerShell", extensions: ["ps1", "psm1", "psd1"],
        lineComments: ["#"], blockComments: [("<#", "#>")], strings: [StringRule("\""), StringRule("'", backslashEscapes: false)],
        keywords: "begin break catch class continue data do dynamicparam else elseif end exit filter finally for foreach from function if in param process return switch throw trap try until using var while",
        constants: "$true $false $null", caseInsensitive: true, variablePrefixes: ["$"])

    public static let lua = Language(
        id: "lua", name: "Lua", extensions: ["lua"], shebangs: ["lua"],
        lineComments: ["--"], blockComments: [("--[[", "]]")], strings: [StringRule("[[", multiline: true), StringRule("\""), StringRule("'")],
        keywords: "and break do else elseif end for function goto if in local not or repeat return then until while",
        constants: "true false nil")

    public static let dart = Language(
        id: "dart", name: "Dart", extensions: ["dart"],
        lineComments: ["//"], blockComments: cComments, strings: [StringRule("'''", multiline: true), StringRule("\"\"\"", multiline: true), StringRule("\""), StringRule("'")],
        keywords: "abstract as assert async await break case catch class const continue default deferred do dynamic else enum export extends extension external factory final finally for get if implements import in interface is late library mixin new on operator part required rethrow return set static super switch sync this throw try typedef var void while with yield",
        types: "int double num bool String List Map Set Future Stream Object",
        constants: "true false null", capitalizedAreTypes: true, decoratorPrefix: "@")

    public static let r = Language(
        id: "r", name: "R", extensions: ["r", "rmd"],
        lineComments: ["#"], strings: cStrings,
        keywords: "if else repeat while function for in next break return library require",
        constants: "TRUE FALSE NULL NA NaN Inf")

    public static let dockerfile = Language(
        id: "dockerfile", name: "Dockerfile", extensions: ["dockerfile"], fileNames: ["Dockerfile", "dockerfile", "Containerfile"],
        lineComments: ["#"], strings: [StringRule("\""), StringRule("'")],
        keywords: "FROM RUN CMD LABEL MAINTAINER EXPOSE ENV ADD COPY ENTRYPOINT VOLUME USER WORKDIR ARG ONBUILD STOPSIGNAL HEALTHCHECK SHELL AS",
        variablePrefixes: ["$"])

    public static let makefile = Language(
        id: "makefile", name: "Makefile", extensions: ["mk", "mak"], fileNames: ["Makefile", "makefile", "GNUmakefile"],
        lineComments: ["#"], strings: cStrings,
        keywords: "ifeq ifneq ifdef ifndef else endif include define endef export override .PHONY",
        variablePrefixes: ["$"])

    public static let yaml = Language(
        id: "yaml", name: "YAML", family: .yaml, extensions: ["yaml", "yml"],
        fileNames: [".clang-format", ".gitlab-ci.yml"],
        lineComments: ["#"], strings: [StringRule("\""), StringRule("'", backslashEscapes: false, doubledEscapes: true)],
        constants: "true false null yes no on off ~")

    public static let toml = Language(
        id: "toml", name: "TOML", family: .ini, extensions: ["toml"], fileNames: ["Cargo.lock", "Pipfile"],
        lineComments: ["#"], strings: [StringRule("\"\"\"", multiline: true), StringRule("'''", multiline: true), StringRule("\""), StringRule("'", backslashEscapes: false)],
        constants: "true false")

    public static let ini = Language(
        id: "ini", name: "INI / Properties", family: .ini,
        extensions: ["ini", "cfg", "conf", "properties", "editorconfig", "gitconfig", "desktop"],
        fileNames: [".gitconfig", ".editorconfig", ".npmrc", ".gitattributes", ".gitignore", ".dockerignore"],
        lineComments: [";", "#"], strings: [StringRule("\"")], constants: "true false yes no on off")

    public static let xml = Language(
        id: "xml", name: "XML", family: .markup,
        extensions: ["xml", "plist", "svg", "xsd", "xsl", "xslt", "csproj", "fsproj", "storyboard", "xib", "entitlements", "rss", "atom"],
        strings: [StringRule("\"", backslashEscapes: false), StringRule("'", backslashEscapes: false)])

    public static let html = Language(
        id: "html", name: "HTML", family: .markup, extensions: ["html", "htm", "xhtml", "vue", "svelte"],
        strings: [StringRule("\"", backslashEscapes: false), StringRule("'", backslashEscapes: false)])

    public static let css = Language(
        id: "css", name: "CSS", family: .css, extensions: ["css", "scss", "sass", "less"],
        lineComments: [], blockComments: cComments, strings: cStrings,
        keywords: "!important @media @import @font-face @keyframes @supports @layer @container @use @mixin @include @extend @if @else @each @return @function",
        constants: "inherit initial unset auto none")

    public static let markdown = Language(
        id: "markdown", name: "Markdown", family: .markdown,
        extensions: ["md", "markdown", "mdown", "mkd", "mdx"], fileNames: ["README", "CHANGELOG"])

    public static let log = Language(
        id: "log", name: "Log", family: .log, extensions: ["log", "out"],
        strings: [StringRule("\"")])

    public static let diff = Language(
        id: "diff", name: "Diff", family: .diff, extensions: ["diff", "patch"])

    /// Comma-, tab-, semicolon- or pipe-separated values: each column its own colour.
    public static let csv = Language(
        id: "csv", name: "CSV / TSV", family: .csv, extensions: ["csv", "tsv", "tab", "psv"])

    /// Every language, in menu order.
    public static let all: [Language] = [
        plain, c, cpp, csharp, css, csv, dart, diff, dockerfile, go, html, ini, java, javascript, json, kotlin,
        log, lua, makefile, markdown, php, powershell, python, r, ruby, rust, shell, sql, swift, toml, typescript, xml, yaml,
    ]
}
