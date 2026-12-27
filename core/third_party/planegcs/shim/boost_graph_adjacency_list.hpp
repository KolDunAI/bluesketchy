// BlueSketch shim: minimal replacement for the boost::adjacency_list subset
// used by PlaneGCS (undirected graph + connected components).
#pragma once
#include <cstddef>
#include <numeric>
#include <vector>
namespace boost {
struct vecS {};
struct undirectedS {};
template<class A = vecS, class B = vecS, class C = undirectedS>
struct adjacency_list {
    std::vector<std::vector<int>> adj;
};
template<class A, class B, class C>
inline int add_vertex(adjacency_list<A, B, C>& g) {
    g.adj.emplace_back();
    return int(g.adj.size()) - 1;
}
template<class A, class B, class C>
inline void add_edge(int u, int v, adjacency_list<A, B, C>& g) {
    g.adj[u].push_back(v);
    g.adj[v].push_back(u);
}
template<class A, class B, class C>
inline std::size_t num_vertices(const adjacency_list<A, B, C>& g) { return g.adj.size(); }
template<class A, class B, class C>
inline int connected_components(const adjacency_list<A, B, C>& g, int* comp) {
    const int n = int(g.adj.size());
    for (int i = 0; i < n; ++i) comp[i] = -1;
    int c = 0;
    std::vector<int> stack;
    for (int s = 0; s < n; ++s) {
        if (comp[s] >= 0) continue;
        comp[s] = c;
        stack.push_back(s);
        while (!stack.empty()) {
            int u = stack.back(); stack.pop_back();
            for (int v : g.adj[u]) if (comp[v] < 0) { comp[v] = c; stack.push_back(v); }
        }
        ++c;
    }
    return c;
}
}  // namespace boost
